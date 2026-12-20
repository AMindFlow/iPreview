namespace IPreview;

internal sealed class VideoSeek
{
    private sealed record Request(double Seconds, double Started);
    private Request? active;

    internal double? Target { get; private set; }

    // Keep one request in flight. Untagged engine reports can only acknowledge that request.
    internal double? RequestPosition(double seconds, double now)
    {
        Target = seconds;
        return active is null ? Start(seconds, now) : null;
    }

    internal double? Observe(double seconds, double now, bool playing, double rate = 1)
    {
        if (active is not { } request)
            return null;

        var age = now - request.Started;
        var delta = seconds - request.Seconds;
        const double seekTolerance = 0.08;
        var ahead = playing ? Math.Min(age, 0.65) * rate + seekTolerance : seekTolerance;
        // A seek that an engine cannot complete must eventually return to its actual position.
        if ((delta < -seekTolerance || delta > ahead) && age < 1.5)
            return null;

        active = null;
        if (Target is { } target && target != request.Seconds)
            return Start(target, now);

        Target = null;
        return null;
    }

    internal void Reset()
    {
        active = null;
        Target = null;
    }

    private double Start(double seconds, double now)
    {
        active = new(seconds, now);
        return seconds;
    }
}
