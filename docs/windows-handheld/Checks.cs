#nullable enable
using System;
using System.IO;
using System.Threading.Tasks;
using HandheldReading;

public static class Checks
{
    private static void Check(bool condition, string label)
    {
        if (!condition) throw new InvalidOperationException(label);
        Console.WriteLine("PASS " + label);
    }

    public static async Task Run()
    {
        string FileName(string name) => Path.Combine(Path.GetTempPath(), name);
        var zh = FileName("故事 [中文].cbz");
        var en = FileName("Story [en].CBZ");
        var extra = FileName("Story [CN].cbz");
        var two = new[] { zh, en };
        var books = Editions.Find(zh, two)!;
        Check(books.Companion == en && !books.OriginalIsEnglish, "different titles in one pair");
        Check(Editions.Find(en, two)?.OriginalIsEnglish == true, "start from English");
        Check(Editions.Find(zh, new[] { zh }) == null, "unpaired book");
        Check(Editions.Find(en, new[] { zh, en, extra })?.Companion == extra, "match by title");
        Check(Editions.Find(en, new[] { zh, en, extra, FileName("Story [ZH].cbz") }) == null,
            "reject ambiguous matches");
        Check(Editions.Find(zh, new[] { zh, Path.ChangeExtension(en, "pdf") }) == null,
            "ignore other formats");
        Check(Editions.Find(zh, new[] { zh, FileName(Path.Combine("other", "Story [EN].cbz")) }) == null,
            "ignore other folders");
        Check(Editions.Find(zh, new[] { zh, FileName("Story [EN][CN].cbz") }) == null,
            "reject conflicting tags");

        var page = new Spread(1, 1);
        var spread = new Spread(2, 2);
        int calls = 0;
        var ready = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
        using var reader = new ParallelReading<string>(books, 5, 5, (path, visible, token) =>
        {
            calls++;
            return visible == page ? ready.Task : Task.FromResult(path + visible);
        });
        foreach (var invalid in new[] { new Spread(-1, 1), new Spread(0, 0), new Spread(4, 2) })
        {
            try { reader.Show(invalid, "bad"); throw new Exception("Unexpected invalid spread"); }
            catch (ArgumentOutOfRangeException) { Check(reader.Artwork == null, "reject " + invalid); }
        }
        reader.Show(page, "Chinese 2");
        var preload = reader.PreloadAsync();
        var toggle = reader.ToggleAsync();
        Check(!toggle.IsCompleted && reader.Artwork == "Chinese 2" && !await reader.ToggleAsync(),
            "keep original during early press and ignore repeated presses");
        ready.SetResult("English 2");
        Check(await toggle && calls == 1 && reader.Artwork == await preload && reader.IsEnglish,
            "share in-flight decode");
        Check(await reader.ToggleAsync() && calls == 1 && reader.Artwork == "Chinese 2",
            "instant return without another decode");
        reader.Show(spread, "Chinese 3-4");
        await reader.PreloadAsync();
        Check(await reader.ToggleAsync() && reader.Artwork == en + spread &&
            reader.Visible == spread && reader.ProgressKey == zh, "spread and progress ownership");
        reader.Show(new Spread(4, 1), "English 5");
        Check(await reader.ToggleAsync() && reader.Artwork == zh + new Spread(4, 1),
            "navigate while reading companion");

        using var mismatch = new ParallelReading<string>(books, 5, 4, (_, _, _) => throw new Exception());
        mismatch.Show(page, "original");
        Check(await mismatch.PreloadAsync() == null && !await mismatch.ToggleAsync()
            && mismatch.Artwork == "original", "reject unequal page counts before decoding");

        int attempts = 0;
        using var retry = new ParallelReading<string>(books, 5, 5, (_, _, _) =>
            ++attempts == 1 ? throw new InvalidDataException() : Task.FromResult("recovered"));
        retry.Show(page, "original");
        Check(!await retry.ToggleAsync() && retry.Artwork == "original", "preserve page on error");
        Check(await retry.ToggleAsync() && retry.Artwork == "recovered", "allow manual retry");

        attempts = 0;
        retry.Show(page, "translated");
        Check(await retry.PreloadAsync() == null && await retry.ToggleAsync() && attempts == 2,
            "retry a failed preload on the first press");

        // A slow decoder can finish even after cancellation. Neither stale result may be shown.
        var entered = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        var slow = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
        var latest = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
        using var fast = new ParallelReading<string>(books, 5, 5, (_, visible, _) =>
            { entered.TrySetResult(true); return visible == page ? slow.Task : latest.Task; });
        fast.Show(page, "old");
        var first = fast.ToggleAsync();
        await entered.Task;
        fast.LeavePage();
        fast.Show(spread, "new");
        var second = fast.ToggleAsync();
        slow.SetResult("stale");
        Check(!await first && fast.Artwork == "new", "ignore late completion after page turn");
        fast.Dispose();
        latest.SetResult("too late");
        Check(!await second && fast.Artwork == null, "ignore completion after close");
    }
}
