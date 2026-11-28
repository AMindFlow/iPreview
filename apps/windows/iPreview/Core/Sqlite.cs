using System.Runtime.InteropServices;

namespace IPreview;

internal sealed class Sqlite : IDisposable
{
    private const int Ok = 0;
    private const int Row = 100;
    private const int Done = 101;
    private const int Null = 5;
    private const string Library = "winsqlite3.dll";
    private IntPtr database;

    internal sealed class Failure(string message, int code) : InvalidOperationException(message)
    {
        public bool IsIncompatible => (code & 0xff) is 1 or 11 or 17 or 19 or 26;
    }

    internal event Action? WriteCompleted;

    public Sqlite(string path, bool readOnly = false)
    {
        try
        {
            const int readWriteCreate = 0x00000002 | 0x00000004;
            Check(sqlite3_open_v2(path, out database, readOnly ? 0x00000001 : readWriteCreate, IntPtr.Zero));
            Check(sqlite3_busy_timeout(database, 3000));
            ExecuteScript("PRAGMA foreign_keys = ON;");
        }
        catch
        {
            Dispose();
            throw;
        }
    }

    public void ExecuteScript(string script)
    {
        var result = sqlite3_exec(database, script, IntPtr.Zero, IntPtr.Zero, out var message);
        if (result == Ok)
            return;
        try
        {
            throw new Failure(Marshal.PtrToStringUTF8(message) ?? ErrorMessage, result);
        }
        finally
        {
            sqlite3_free(message);
        }
    }

    public void Execute(string sql, params object?[] values)
    {
        WithStatement(sql, values, statement =>
        {
            var result = sqlite3_step(statement);
            if (result != Done)
                Check(result);
            return true;
        });
        if (sqlite3_get_autocommit(database) != 0)
            WriteCompleted?.Invoke();
    }

    public List<T> Query<T>(string sql, Func<Fields, T> project, params object?[] values) =>
        WithStatement(sql, values, statement =>
        {
            var rows = new List<T>();
            int result;
            while ((result = sqlite3_step(statement)) == Row)
                rows.Add(project(new Fields(statement)));
            if (result != Done)
                Check(result);
            return rows;
        });

    public void InTransaction(Action action, bool write = true) =>
        InTransaction(() =>
        {
            action();
            return true;
        }, write);

    public T InTransaction<T>(Func<T> action, bool write = true)
    {
        ExecuteScript(write ? "BEGIN IMMEDIATE;" : "BEGIN;");
        T result;
        try
        {
            result = action();
            ExecuteScript("COMMIT;");
        }
        catch
        {
            if (sqlite3_get_autocommit(database) == 0)
                ExecuteScript("ROLLBACK;");
            throw;
        }
        if (write)
            WriteCompleted?.Invoke();
        return result;
    }

    public void BackupTo(Sqlite destination)
    {
        var backup = sqlite3_backup_init(destination.database, "main", database, "main");
        if (backup == IntPtr.Zero)
            throw new Failure(destination.ErrorMessage, sqlite3_errcode(destination.database));
        var copied = sqlite3_backup_step(backup, -1);
        var finished = sqlite3_backup_finish(backup);
        if (copied != Done)
            throw new Failure(destination.ErrorMessage, copied);
        destination.Check(finished);
    }

    private T WithStatement<T>(string sql, object?[] values, Func<IntPtr, T> action)
    {
        Check(sqlite3_prepare_v2(database, sql, -1, out var statement, IntPtr.Zero));
        try
        {
            for (var index = 0; index < values.Length; index++)
            {
                var parameter = index + 1;
                var result = values[index] switch
                {
                    null => sqlite3_bind_null(statement, parameter),
                    string text => sqlite3_bind_text(statement, parameter, text, -1, new IntPtr(-1)),
                    long number => sqlite3_bind_int64(statement, parameter, number),
                    int number => sqlite3_bind_int64(statement, parameter, number),
                    _ => throw new ArgumentException("Unsupported SQLite parameter.")
                };
                Check(result);
            }
            return action(statement);
        }
        finally
        {
            sqlite3_finalize(statement);
        }
    }

    private void Check(int result)
    {
        if (result != Ok)
            throw new Failure(ErrorMessage, result);
    }

    private string ErrorMessage => database == IntPtr.Zero
        ? "无法打开媒体库数据库。"
        : Marshal.PtrToStringUTF8(sqlite3_errmsg(database)) ?? "媒体库数据库错误。";

    public void Dispose()
    {
        if (database == IntPtr.Zero)
            return;
        sqlite3_close(database);
        database = IntPtr.Zero;
    }

    public readonly struct Fields(IntPtr statement)
    {
        public long Number(int index) => sqlite3_column_int64(statement, index);
        public long? NullableNumber(int index) => sqlite3_column_type(statement, index) == Null ? null : Number(index);
        public string? NullableText(int index) => Marshal.PtrToStringUTF8(sqlite3_column_text(statement, index));
        public string Text(int index) => NullableText(index)
            ?? throw new InvalidOperationException("Unexpected NULL in catalog database.");
    }

    [DllImport(Library, ExactSpelling = true, CallingConvention = CallingConvention.Cdecl)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern IntPtr sqlite3_backup_init(IntPtr destination,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string destinationName, IntPtr source,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string sourceName);

    [DllImport(Library, ExactSpelling = true, CallingConvention = CallingConvention.Cdecl)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern int sqlite3_backup_step(IntPtr backup, int pages);

    [DllImport(Library, ExactSpelling = true, CallingConvention = CallingConvention.Cdecl)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern int sqlite3_backup_finish(IntPtr backup);

    [DllImport(Library, ExactSpelling = true, CallingConvention = CallingConvention.Cdecl)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern int sqlite3_errcode(IntPtr database);

    [DllImport(Library, ExactSpelling = true, CallingConvention = CallingConvention.Cdecl)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern int sqlite3_open_v2([MarshalAs(UnmanagedType.LPUTF8Str)] string path,
        out IntPtr database, int flags, IntPtr vfs);

    [DllImport(Library, ExactSpelling = true, CallingConvention = CallingConvention.Cdecl)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern int sqlite3_close(IntPtr database);

    [DllImport(Library, ExactSpelling = true, CallingConvention = CallingConvention.Cdecl)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern IntPtr sqlite3_errmsg(IntPtr database);

    [DllImport(Library, ExactSpelling = true, CallingConvention = CallingConvention.Cdecl)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern int sqlite3_busy_timeout(IntPtr database, int milliseconds);

    [DllImport(Library, ExactSpelling = true, CallingConvention = CallingConvention.Cdecl)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern int sqlite3_get_autocommit(IntPtr database);

    [DllImport(Library, ExactSpelling = true, CallingConvention = CallingConvention.Cdecl)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern int sqlite3_exec(IntPtr database, [MarshalAs(UnmanagedType.LPUTF8Str)] string sql,
        IntPtr callback, IntPtr argument, out IntPtr message);

    [DllImport(Library, ExactSpelling = true, CallingConvention = CallingConvention.Cdecl)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern void sqlite3_free(IntPtr memory);

    [DllImport(Library, ExactSpelling = true, CallingConvention = CallingConvention.Cdecl)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern int sqlite3_prepare_v2(IntPtr database, [MarshalAs(UnmanagedType.LPUTF8Str)] string sql,
        int length, out IntPtr statement, IntPtr tail);

    [DllImport(Library, ExactSpelling = true, CallingConvention = CallingConvention.Cdecl)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern int sqlite3_bind_text(IntPtr statement, int index,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string value, int length, IntPtr destructor);

    [DllImport(Library, ExactSpelling = true, CallingConvention = CallingConvention.Cdecl)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern int sqlite3_bind_int64(IntPtr statement, int index, long value);

    [DllImport(Library, ExactSpelling = true, CallingConvention = CallingConvention.Cdecl)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern int sqlite3_bind_null(IntPtr statement, int index);

    [DllImport(Library, ExactSpelling = true, CallingConvention = CallingConvention.Cdecl)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern int sqlite3_step(IntPtr statement);

    [DllImport(Library, ExactSpelling = true, CallingConvention = CallingConvention.Cdecl)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern int sqlite3_finalize(IntPtr statement);

    [DllImport(Library, ExactSpelling = true, CallingConvention = CallingConvention.Cdecl)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern long sqlite3_column_int64(IntPtr statement, int index);

    [DllImport(Library, ExactSpelling = true, CallingConvention = CallingConvention.Cdecl)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern int sqlite3_column_type(IntPtr statement, int index);

    [DllImport(Library, ExactSpelling = true, CallingConvention = CallingConvention.Cdecl)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    private static extern IntPtr sqlite3_column_text(IntPtr statement, int index);
}
