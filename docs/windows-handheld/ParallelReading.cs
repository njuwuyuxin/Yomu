#nullable enable
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;

namespace HandheldReading;

public sealed record Editions(string Original, string Companion, bool OriginalIsEnglish)
{
    private static readonly Regex Tag = new(@"\[(中文|ZH|CN|EN|英文)\]",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    // Supply the local paths from a single directory scan. Do not guess across folders.
    public static Editions? Find(string original, IEnumerable<string> siblings)
    {
        var comparer = StringComparer.OrdinalIgnoreCase;
        var extension = Path.GetExtension(original);
        if (!Path.IsPathFullyQualified(original) ||
            extension.ToLowerInvariant() is not (".cbz" or ".zip" or ".pdf" or ".epub" or ".cbr" or ".cb7"))
            return null;

        var files = new List<(string Path, string Stem, bool English)>();
        foreach (var path in siblings.Distinct(comparer))
        {
            if (!comparer.Equals(Path.GetDirectoryName(path), Path.GetDirectoryName(original)) ||
                !comparer.Equals(Path.GetExtension(path), extension)) continue;
            var name = Path.GetFileNameWithoutExtension(path);
            var matches = Tag.Matches(name);
            if (matches.Count == 0) continue;
            if (matches.Count != 1) return null;
            var language = matches[0].Groups[1].Value;
            files.Add((path, Tag.Replace(name, "").Trim(),
                comparer.Equals(language, "EN") || language == "英文"));
        }

        int index = files.FindIndex(f => comparer.Equals(f.Path, original));
        if (index < 0) return null;
        var source = files[index];
        if (files.Count > 2)
            files.RemoveAll(f => !comparer.Equals(f.Stem, source.Stem));
        if (files.Count != 2 || files[0].English == files[1].English) return null;
        var companion = files.Single(f => f.English != source.English);
        return new Editions(original, companion.Path, source.English);
    }
}

public readonly record struct Spread(int First, int Count);

// Call on one UI thread. The host owns navigation, image lifetimes and progress.
// T is an immutable handle to a fully decoded page or spread in the host's cache.
public sealed class ParallelReading<T> : IDisposable where T : class
{
    private readonly Editions books;
    private readonly int pageCount;
    private readonly Func<string, Spread, CancellationToken, Task<T>> decode;
    private readonly SemaphoreSlim decoder = new(1, 1);
    private CancellationTokenSource? view;
    private Task<T?>? pending;
    private T? standby;
    private bool switching;
    private bool closed;

    public string ProgressKey => books.Original;
    public bool IsCompanion { get; private set; }
    public bool IsEnglish => IsCompanion != books.OriginalIsEnglish;
    public Spread Visible { get; private set; }
    public T? Artwork { get; private set; }
    public bool CanSwitch { get; }

    public ParallelReading(Editions books, int originalPages, int companionPages,
        Func<string, Spread, CancellationToken, Task<T>> decode)
    {
        this.books = books;
        pageCount = originalPages;
        CanSwitch = originalPages > 0 && originalPages == companionPages;
        this.decode = decode;
    }

    // Invalidate immediately on navigation, before the new foreground image is ready.
    public void LeavePage()
    {
        var previous = view;
        view = null;
        pending = null;
        standby = null;
        switching = false;
        previous?.Cancel();
        previous?.Dispose();
    }

    public void Show(Spread visible, T artwork)
    {
        if (closed) throw new ObjectDisposedException(nameof(ParallelReading<T>));
        if (pageCount <= 0 || visible.First < 0 || visible.Count is < 1 or > 2 || visible.First > pageCount - visible.Count)
            throw new ArgumentOutOfRangeException(nameof(visible));
        LeavePage();
        Visible = visible;
        Artwork = artwork;
        view = new CancellationTokenSource();
    }

    // Only prefetch after the foreground image and page turn are complete.
    public Task<T?> PreloadAsync()
    {
        if (view == null || !CanSwitch) return Task.FromResult<T?>(null);
        if (standby != null) return Task.FromResult<T?>(standby);
        var path = IsCompanion ? books.Original : books.Companion;
        var spread = Visible;
        var token = view.Token;
        return pending ??= Task.Run(() => LoadAsync(path, spread, token));
    }

    private async Task<T?> LoadAsync(string path, Spread spread, CancellationToken token)
    {
        try
        {
            await decoder.WaitAsync(token).ConfigureAwait(false);
            try
            {
                token.ThrowIfCancellationRequested();
                var image = await decode(path, spread, token).ConfigureAwait(false);
                return token.IsCancellationRequested ? null : image;
            }
            finally { decoder.Release(); }
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { return null; }
        catch (IOException) { return null; }
        catch (InvalidDataException) { return null; }
        catch (UnauthorizedAccessException) { return null; }
    }

    public async Task<bool> ToggleAsync()
    {
        var current = view;
        if (current == null || !CanSwitch || switching) return false;
        switching = true;
        try
        {
            // A background failure should not consume the first deliberate press.
            if (pending is { IsCompletedSuccessfully: true, Result: null }) pending = null;
            var image = await PreloadAsync();
            if (current != view) return false;
            pending = null;
            if (image == null) return false;
            standby = Artwork;
            Artwork = image;
            IsCompanion = !IsCompanion;
            return true;
        }
        finally
        {
            if (current == view) switching = false;
        }
    }

    public void Dispose()
    {
        closed = true;
        LeavePage();
        Artwork = null;
    }
}
