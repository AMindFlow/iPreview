namespace IPreview;

internal sealed record LibraryBackupSettings(string? Directory = null, string Frequency = BackupInterval.Default,
    DateTimeOffset? LastSuccess = null, int? MonthlyAnchorDay = null)
{
    internal LibraryBackupSettings ChangeFrequency(string frequency, TimeZoneInfo zone)
    {
        BackupInterval.ForCode(frequency);
        return frequency == Frequency ? this : this with
        {
            Frequency = frequency,
            MonthlyAnchorDay = frequency == "1mo" && LastSuccess is { } previous
                ? TimeZoneInfo.ConvertTime(previous, zone).Day : null
        };
    }
}

internal sealed record BackupInterval(string Code, int Length, char Unit)
{
    internal const string Default = "1d";

    internal static readonly IReadOnlyList<BackupInterval> Options =
    [
        new("1h", 1, 'h'), new("2h", 2, 'h'), new("4h", 4, 'h'),
        new("8h", 8, 'h'), new("12h", 12, 'h'), new("24h", 24, 'h'),
        new("1d", 1, 'd'), new("3d", 3, 'd'), new("5d", 5, 'd'),
        new("7d", 7, 'd'), new("14d", 14, 'd'), new("1mo", 1, 'm')
    ];

    internal static BackupInterval ForCode(string code) =>
        Options.FirstOrDefault(interval => interval.Code == code)
        ?? throw new InvalidDataException("自动备份频率无效。");

    internal DateTimeOffset Next(DateTimeOffset previous, int? monthlyAnchorDay, TimeZoneInfo zone)
    {
        if (Unit == 'h')
            return previous.AddHours(Length);
        var local = TimeZoneInfo.ConvertTime(previous, zone).DateTime;
        if (Unit == 'm')
        {
            var next = local.AddMonths(1);
            var day = Math.Min(monthlyAnchorDay ?? local.Day, DateTime.DaysInMonth(next.Year, next.Month));
            local = next.AddDays(day - next.Day);
        }
        else
            local = local.AddDays(Length);

        if (zone.IsInvalidTime(local))
            local += zone.GetUtcOffset(local.AddDays(1)) - zone.GetUtcOffset(local.AddDays(-1));
        var offset = zone.IsAmbiguousTime(local) ? zone.GetAmbiguousTimeOffsets(local).Max() : zone.GetUtcOffset(local);
        return new(local, offset);
    }
}
