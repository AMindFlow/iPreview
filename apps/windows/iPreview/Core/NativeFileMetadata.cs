using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using Microsoft.Win32.SafeHandles;

namespace IPreview;

internal sealed unsafe class NativeFileMetadata : IDisposable
{
    private const string Library = "IPreviewMetadataNative";
    private static readonly UTF8Encoding Utf8 = new(false, true);
    private static readonly ReadBytes ReadCallback = ReadFile;
    private static readonly WriteBytes FileCallback = WriteFile;
    private static readonly WriteBytes HashCallback = WriteHash;
    private readonly Document document;

    private NativeFileMetadata(Document document) => this.document = document;

    internal string Title => Marshal.PtrToStringUTF8(ip_metadata_title(document))!;
    internal string Artist => Marshal.PtrToStringUTF8(ip_metadata_artist(document))!;

    internal static NativeFileMetadata Open(FileStream file, string extension)
    {
        var context = GCHandle.Alloc(file);
        try
        {
            var result = ip_metadata_open(extension[1..], checked((ulong)file.Length), ReadCallback,
                GCHandle.ToIntPtr(context), out var document);
            if (result == 0)
                return new NativeFileMetadata(document);
            document.Dispose();
            throw Failure(result);
        }
        catch (Exception error) when (error is DllNotFoundException or EntryPointNotFoundException or BadImageFormatException)
        {
            throw new IOException("无法载入媒体元信息组件。", error);
        }
        finally { context.Free(); }
    }

    [StructLayout(LayoutKind.Sequential)]
    internal readonly struct VideoArtworkRange(ulong offset, ulong length)
    {
        internal readonly ulong Offset = offset;
        internal readonly ulong Length = length;
    }

    internal static IReadOnlyList<VideoArtworkRange> FindVideoArtwork(FileStream file, string format)
    {
        const int capacity = 8;
        const ulong maxArtworkBytes = 16 * 1024 * 1024;
        var fileSize = checked((ulong)file.Length);
        var context = GCHandle.Alloc(file);
        try
        {
            VideoArtworkRange* ranges = stackalloc VideoArtworkRange[capacity];
            var count = ip_video_artwork(format, fileSize, ReadCallback, GCHandle.ToIntPtr(context),
                ranges, (nuint)capacity);
            if (count > (nuint)capacity)
                return [];

            var candidates = new List<VideoArtworkRange>((int)count);
            for (var index = 0; index < (int)count; index++)
            {
                var range = ranges[index];
                if (range.Length > 0 && range.Length <= maxArtworkBytes &&
                    range.Offset <= fileSize && range.Length <= fileSize - range.Offset)
                    candidates.Add(range);
            }
            return candidates;
        }
        catch (Exception error) when (error is DllNotFoundException or EntryPointNotFoundException or BadImageFormatException)
        {
            throw new IOException("无法载入媒体元信息组件。", error);
        }
        finally { context.Free(); }
    }

    internal void Write(FileStream source, FileStream output, string title, string artist)
    {
        if (title.Contains('\0') || artist.Contains('\0'))
            throw Failure(2);
        try
        {
            Utf8.GetByteCount(title);
            Utf8.GetByteCount(artist);
        }
        catch (EncoderFallbackException error)
        {
            throw new IOException("请输入有效的标题和艺人。", error);
        }
        Render(source, output, FileCallback, title, artist);
    }

    internal string UnchangedSHA256(FileStream source)
    {
        using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        Render(source, hash, HashCallback, null, null);
        return Convert.ToHexStringLower(hash.GetHashAndReset());
    }

    private void Render(FileStream source, object destination, WriteBytes writer, string? title, string? artist)
    {
        var input = GCHandle.Alloc(source);
        try
        {
            var output = GCHandle.Alloc(destination);
            try
            {
                var result = ip_metadata_render(document, title, artist, ReadCallback, GCHandle.ToIntPtr(input),
                    writer, GCHandle.ToIntPtr(output));
                if (result != 0)
                    throw Failure(result);
            }
            finally { output.Free(); }
        }
        finally { input.Free(); }
    }

    private static int ReadFile(IntPtr context, ulong offset, byte* bytes, nuint count)
    {
        try
        {
            var source = (FileStream)GCHandle.FromIntPtr(context).Target!;
            source.Position = checked((long)offset);
            source.ReadExactly(new Span<byte>(bytes, checked((int)count)));
            return 0;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or OverflowException) { return 1; }
    }

    private static int WriteFile(IntPtr context, byte* bytes, nuint count)
    {
        try
        {
            var destination = (FileStream)GCHandle.FromIntPtr(context).Target!;
            destination.Write(new ReadOnlySpan<byte>(bytes, checked((int)count)));
            return 0;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or OverflowException) { return 1; }
    }

    private static int WriteHash(IntPtr context, byte* bytes, nuint count)
    {
        try
        {
            var destination = (IncrementalHash)GCHandle.FromIntPtr(context).Target!;
            destination.AppendData(new ReadOnlySpan<byte>(bytes, checked((int)count)));
            return 0;
        }
        catch (Exception error) when (error is CryptographicException or OverflowException) { return 1; }
    }

    private static IOException Failure(int result) => new(result switch
    {
        1 => "无法安全编辑此文件的容器布局或标签。",
        2 => "标题或艺人无效，或超出当前文件格式的限制。",
        3 => "读取或写入媒体元信息失败。",
        _ => $"媒体元信息组件返回未知错误（{result}）。",
    });

    public void Dispose() => document.Dispose();

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate int ReadBytes(IntPtr context, ulong offset, byte* bytes, nuint count);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate int WriteBytes(IntPtr context, byte* bytes, nuint count);

    private sealed class Document() : SafeHandleZeroOrMinusOneIsInvalid(true)
    {
        protected override bool ReleaseHandle()
        {
            ip_metadata_close(handle);
            return true;
        }
    }

    [DllImport(Library, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.AssemblyDirectory)]
    private static extern int ip_metadata_open([MarshalAs(UnmanagedType.LPUTF8Str)] string format,
        ulong size, ReadBytes read, IntPtr context, out Document metadata);

    [DllImport(Library, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.AssemblyDirectory)]
    private static extern nuint ip_video_artwork([MarshalAs(UnmanagedType.LPUTF8Str)] string format,
        ulong size, ReadBytes read, IntPtr context, VideoArtworkRange* ranges, nuint capacity);

    [DllImport(Library, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.AssemblyDirectory)]
    private static extern void ip_metadata_close(IntPtr metadata);

    [DllImport(Library, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.AssemblyDirectory)]
    private static extern IntPtr ip_metadata_title(Document metadata);

    [DllImport(Library, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.AssemblyDirectory)]
    private static extern IntPtr ip_metadata_artist(Document metadata);

    [DllImport(Library, CallingConvention = CallingConvention.Cdecl, ExactSpelling = true)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.AssemblyDirectory)]
    private static extern int ip_metadata_render(Document metadata, [MarshalAs(UnmanagedType.LPUTF8Str)] string? title,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string? artist, ReadBytes read, IntPtr input, WriteBytes write, IntPtr output);
}
