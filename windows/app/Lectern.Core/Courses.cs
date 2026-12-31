// The school's Canvas and the word lists that are made from a class's documents: what app/canvas.swift and
// app/dictionary.swift do on the Mac.
using System.Net;

namespace Lectern.Core;

public sealed class Courses : ICourses, IDisposable
{
    const int MostFiles = 40, MostPages = 20, MostOwnFiles = 30;
    const string NotConnected = "Connect Canvas first.";

    readonly LecternPaths _paths;
    readonly CanvasFile _file;
    readonly IDocumentReader _reader;
    readonly IRecycleBin _bin;
    readonly Func<HttpMessageHandler>? _transport;
    readonly CancellationTokenSource _closing = new();
    readonly SemaphoreSlim _lists = new(1);   // one at a time writes word lists
    readonly Lock _gate = new();
    CoursesStatus _status;

    public Courses(LecternPaths paths, ISecretKeeper secrets, IDocumentReader reader, IRecycleBin bin, Func<HttpMessageHandler>? transport = null)
    {
        (_paths, _reader, _bin, _transport) = (paths, reader, bin, transport);
        _file = new(paths.Support, secrets);
        _status = new(Connected(), null, "", false);
    }

    /// <summary>A copy of canvas.json without its token, as from another PC, is no connection.</summary>
    CanvasAccount? Connected() => _file.Account is { } account && _file.Token.Length > 0 ? account : null;

    public void Dispose() => _closing.Cancel();

    public CoursesStatus Status { get { lock (_gate) return _status; } }
    public event Action? Changed;
    public string CanvasFolder => Path.Combine(_paths.Meetings, "Canvas");

    void Set(Func<CoursesStatus, CoursesStatus> change)
    {
        lock (_gate) _status = change(_status);
        Changed?.Invoke();
    }

    /// <summary>One thing with Canvas at a time, away from the window's thread, and what came of it in Status.</summary>
    async Task<bool> Do(string busy, Func<CancellationToken, Task<string>> work)
    {
        lock (_gate)
        {
            if (_status.Busy is not null) return false;
            _status = _status with { Busy = busy, Note = "", Failed = false };
        }
        Changed?.Invoke();
        var (note, failed) = ("", true);
        try { (note, failed) = (await Task.Run(() => work(_closing.Token)).ConfigureAwait(false), false); }
        catch (OperationCanceledException) { note = "Stopped."; }
        catch (CanvasException e) { note = e.Message; }
        catch (Exception e)
        {
            Log.Write($"canvas: {e.GetType().Name}: {e.Message}");
            note = e.Message;
        }
        var account = Connected();
        Set(_ => new(account, null, note, failed));
        return !failed;
    }

    CanvasClient Client(Uri origin, string token) => new(origin, token, _transport?.Invoke());

    (CanvasAccount Account, CanvasClient Client) Ask()
    {
        if (_file.Account is not { } account || CanvasNames.Origin(account.Url) is not { } origin || _file.Token is not { Length: > 0 } token) throw new CanvasException(NotConnected);
        return (account, Client(origin, token));
    }

    static string Count(int n, string one) => n == 1 ? $"1 {one}" : $"{n} {one}{(one.EndsWith('s') ? "es" : "s")}";

    // MARK: connect and classes

    public Task<bool> ConnectAsync(string address, string token) => Do("Checking Canvas…", async stop =>
    {
        var origin = CanvasNames.Origin(address) ?? throw new CanvasException("A Canvas address looks like https://canvas.school.edu.");
        token = CanvasNames.CleanToken(token);
        if (token.Length == 0) throw new CanvasException("Paste the access token from Canvas.");
        if (token.Any(c => c is <= ' ' or > '~')) throw new CanvasException("This is no access token: it has a space or a letter in it that no token has.");
        using var canvas = Client(origin, token);
        var user = await canvas.User(stop).ConfigureAwait(false);
        var url = CanvasNames.Written(origin);
        var before = _file.Account is { } old && old.Url == url ? old : null;
        var courses = await canvas.Courses(before?.Ignored ?? [], before?.Courses ?? [], stop).ConfigureAwait(false);
        // Only what Canvas took is kept.
        _file.Token = token;
        _file.Save(new(url, user, courses, before?.Ignored ?? []));
        return courses.Count == 0 ? "Connected. This token sees no classes." : $"Connected. {Count(courses.Count, "class")}.";
    });

    public Task<bool> CheckAsync() => Do("Checking classes…", async stop =>
    {
        var (account, canvas) = Ask();
        using (canvas)
        {
            var user = await canvas.User(stop).ConfigureAwait(false);
            var courses = await canvas.Courses(account.Ignored, account.Courses, stop).ConfigureAwait(false);
            _file.Save(account with { User = user, Courses = courses });
            return courses.Count == 0 ? "This token sees no classes." : $"{Count(courses.Count, "class")}.";
        }
    });

    public Task<bool> RemoveAsync(long id) => Do("Removing…", async stop =>
    {
        if (_file.Account is not { } account || account.Courses.FirstOrDefault(c => c.Id == id) is not { } course) return "";
        await _lists.WaitAsync(stop).ConfigureAwait(false);
        try
        {
            var folder = CourseFolders.Canvas(_paths.Meetings, course.ClassName);
            List<string> gone = Directory.Exists(folder) ? [.. Directory.EnumerateFiles(folder, "*", SearchOption.AllDirectories)] : [];
            if (ListFile(_paths.Meetings, course.ClassName) is { } list && File.Exists(list) && !ListText.IsNoClass(Read(list))) gone.Add(list);
            try { if (gone.Count > 0) _bin.Recycle(gone); }
            catch (IOException e) { throw new CanvasException($"{course.ClassName} was not removed. Its files could not go to the Recycle Bin: {(e.InnerException ?? e).Message}"); }
            try { if (Directory.Exists(folder)) Directory.Delete(folder, recursive: !Directory.EnumerateFiles(folder, "*", SearchOption.AllDirectories).Any()); }
            catch (Exception e) when (Files.IsBusy(e)) { }   // an empty folder harms nobody
        }
        finally { _lists.Release(); }
        _file.Save(account with { Courses = [.. account.Courses.Where(c => c.Id != id)], Ignored = [.. account.Ignored.Append(id).Distinct()] });
        return $"Removed {course.ClassName}.";
    });

    public void Disconnect()
    {
        lock (_gate) if (_status.Busy is not null) return;
        try { _file.Forget(); }
        catch (Exception e) when (Files.IsBusy(e))
        {
            Set(s => s with { Account = Connected(), Note = $"The token could not be deleted: {e.Message}", Failed = true });
            return;
        }
        Set(_ => new(null, null, "Canvas disconnected.", false));
    }

    // MARK: documents

    public int SavedFiles()
    {
        try
        {
            return Directory.Exists(CanvasFolder)
                ? Directory.EnumerateFiles(CanvasFolder, "*", new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = true, MaxRecursionDepth = 6 }).Count(f => !Path.GetFileName(f).StartsWith('.')) : 0;
        }
        catch (Exception e) when (Files.IsBusy(e)) { return 0; }
    }

    readonly Lock _saving = new();

    /// <summary>Saves a document of the school's, but never over something the user changed. What Lectern saved is in
    /// .lectern.json in the course's folder, as hashes. A file that is no longer that stays, and is read as it is. One
    /// that is not in there, from a Mac or put there by hand, goes to the Recycle Bin before another takes its name.</summary>
    void Keep(string root, string file, byte[] data)
    {
        static string Hash(byte[] of) => Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(of));
        lock (_saving)   // Refresh can work on a course while Make word lists does
        {
            var record = Path.Combine(root, ".lectern.json");
            var known = Files.ReadObject(record) ?? [];
            var name = Path.GetRelativePath(root, file).Replace('\\', '/');
            var (fresh, ours) = (Hash(data), CanvasClient.Text(known, name));
            Action? before = null;
            if (File.Exists(file))
            {
                string now;
                try { now = Hash(File.ReadAllBytes(file)); }
                catch (Exception e) when (Files.IsBusy(e)) { Log.Write($"canvas: {name} is in use, so it stays as it is"); return; }
                if (now != fresh && ours is not null && now != ours) { Log.Write($"canvas: {name} was changed on this PC, so it stays as it is"); return; }
                if (now == fresh && ours == fresh) return;
                if (now != fresh && ours is null) before = () => _bin.Recycle([file]);
                if (now == fresh) file = "";   // it only has to be written down
            }
            if (file != "")
            {
                try { WriteBytes(file, data, before); }
                catch (RecycleException e) { Log.Write($"canvas: {name} stays as it is, because it could not go to the Recycle Bin: {e.Message}"); return; }
            }
            known[name] = fresh;
            Files.WriteWhole(record, known.ToJsonString(Files.Json) + "\n");
        }
    }

    sealed class RecycleException(Exception why) : Exception(why.Message, why);

    /// <summary>`before` takes the old file away, once the new one is whole on the disk.</summary>
    static void WriteBytes(string file, byte[] data, Action? before)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(file)!);
        var part = Path.Combine(Path.GetDirectoryName(file)!, $".{Guid.NewGuid():N}.part");
        try
        {
            File.WriteAllBytes(part, data);
            try { before?.Invoke(); }
            catch (Exception e) when (Files.IsBusy(e)) { throw new RecycleException(e); }
            Files.Retry(() => File.Move(part, file, overwrite: true));
        }
        finally { File.Delete(part); }
    }

    /// <summary>One of a course's parts that Canvas does not show this user, such as hidden files, is left out. Without a
    /// connection, or with a token that is no longer good, it stops.</summary>
    static async Task<T?> IfShown<T>(Task<T> ask) where T : class
    {
        try { return await ask.ConfigureAwait(false); }
        catch (CanvasException e) when (e.Refused is not null and not HttpStatusCode.Unauthorized) { return null; }
    }

    /// <summary>A course's syllabus, files and pages, saved under Canvas\class: PDFs in Slides, where the engine looks for
    /// them, and the rest in Resources.</summary>
    async Task Pull(CanvasClient canvas, CanvasCourse course, CancellationToken stop)
    {
        var root = CourseFolders.Canvas(_paths.Meetings, course.ClassName);
        var used = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        string Place(string folder, string name)
        {
            var (stem, ending) = (Path.GetFileNameWithoutExtension(name), Path.GetExtension(name));
            var path = Path.Combine(root, folder, name);
            for (var n = 2; !used.Add(path); n++) path = Path.Combine(root, folder, $"{stem}-{n}{ending}");
            return path;
        }

        var about = await IfShown(canvas.One($"courses/{course.Id}", "include[]=syllabus_body", stop)).ConfigureAwait(false);
        if (CanvasClient.Text(about, "syllabus_body") is { Length: > 0 } syllabus) Keep(root, Path.Combine(root, "syllabus.html"), System.Text.Encoding.UTF8.GetBytes(syllabus));

        var files = 0;
        foreach (var file in await IfShown(canvas.List($"courses/{course.Id}/files", stop: stop)).ConfigureAwait(false) ?? [])
        {
            if (files >= MostFiles) break;
            if (CanvasClient.Yes(file, "locked") || CanvasClient.Yes(file, "hidden") || CanvasClient.Number(file, "size") > CourseFolders.Largest) continue;
            var name = CanvasClient.Text(file, "display_name") ?? CanvasClient.Text(file, "filename") ?? "file";
            if (CanvasNames.DocumentKind(name, CanvasClient.Text(file, "content-type") ?? CanvasClient.Text(file, "content_type") ?? "") is not { } kind) continue;
            if (!Uri.TryCreate(CanvasClient.Text(file, "url"), UriKind.Absolute, out var from)) continue;
            byte[] data;
            try { data = await canvas.Download(from, CourseFolders.Largest, stop).ConfigureAwait(false); }
            catch (CanvasException e) { Log.Write($"canvas: a file of {course.ClassName} was left out: {e.Message}"); continue; }
            Keep(root, Place(kind == "pdf" ? "Slides" : "Resources", CanvasNames.StoredName(name, kind)), data);
            files++;
        }
        foreach (var page in (await IfShown(canvas.List($"courses/{course.Id}/pages", stop: stop)).ConfigureAwait(false) ?? []).Take(MostPages))
        {
            if (CanvasClient.Text(page, "url") is not { Length: > 0 } slug) continue;
            var whole = await IfShown(canvas.One($"courses/{course.Id}/pages/{Uri.EscapeDataString(slug)}", stop: stop)).ConfigureAwait(false);
            if (CanvasClient.Text(whole, "body") is { Length: > 0 } body) Keep(root, Place("Resources", CanvasNames.StoredName(slug, "html")), System.Text.Encoding.UTF8.GetBytes(body));
        }
    }

    /// <summary>The documents of a class on this PC: those from Canvas, and those of its @sources folder.</summary>
    (IReadOnlyList<string> Canvas, IReadOnlyList<string> Own) DocumentsOf(string cls)
    {
        var sources = ListFile(_paths.Meetings, cls) is { } list && File.Exists(list) ? CourseFolders.Expand(ListText.Directive(Read(list), "@sources")) : null;
        return (CourseFolders.Documents(CourseFolders.Canvas(_paths.Meetings, cls), MostFiles + MostPages + 1), CourseFolders.Documents(sources, MostOwnFiles));
    }

    async Task<IReadOnlyList<CourseText>> Texts(IReadOnlyList<string> canvas, IReadOnlyList<string> own, Action<int, int>? at, CancellationToken stop)
    {
        IReadOnlyList<string> all = [.. canvas.Concat(own).Distinct(StringComparer.OrdinalIgnoreCase)];
        var texts = await _reader.ReadAsync(all, at is null ? null : n => at(n, all.Count), stop).ConfigureAwait(false);
        var fromCanvas = canvas.ToHashSet(StringComparer.OrdinalIgnoreCase);
        return [.. all.Where(texts.ContainsKey).Select(f => new CourseText(fromCanvas.Contains(f) && !CourseFolders.IsSyllabus(f) ? TermSource.Canvas : TermSource.Syllabus,
            Path.GetFileName(f), CourseFolders.TextOf(f, texts[f]))).Where(t => !string.IsNullOrWhiteSpace(t.Text))];
    }

    public string AboutDocuments(string cls)
    {
        try
        {
            var (canvas, own) = DocumentsOf(cls);
            List<string> parts = [];
            if (own.Count > 0) parts.Add(Count(own.Count, "course file"));
            if (canvas.Any(CourseFolders.IsSyllabus)) parts.Add("the syllabus");
            if (canvas.Count(f => !CourseFolders.IsSyllabus(f)) is > 0 and var n) parts.Add(Count(n, "document") + " from Canvas");
            if (parts.Count > 0) return $"On this PC: {(parts.Count == 1 ? parts[0] : string.Join(", ", parts[..^1]) + " and " + parts[^1])}.";
        }
        catch (Exception e) when (Files.IsBusy(e)) { }
        return CourseOf(Status.Account, cls) is not null ? "Canvas is connected. Refresh reads this class’s documents." : "No documents on this PC yet.";
    }

    static CanvasCourse? CourseOf(CanvasAccount? account, string cls) =>
        account?.Courses.FirstOrDefault(c => WordLists.Fold(c.ClassName) == WordLists.Fold(cls));

    // MARK: word lists

    /// <summary>The file of a list, whatever case and Unicode form its name has, or where a new one goes. Null: no name for one.</summary>
    static string? ListFile(string meetings, string cls)
    {
        if (!WordLists.IsSafe(cls)) return null;
        var folder = Path.Combine(meetings, "Vocab");
        var name = WordLists.Fold(cls + ".txt");
        return (Directory.Exists(folder) ? Directory.EnumerateFiles(folder, "*.txt").FirstOrDefault(f => WordLists.Fold(Path.GetFileName(f)) == name) : null) ?? Path.Combine(folder, cls + ".txt");
    }

    /// <summary>Throws when it is there and can't be read: writing it then would lose its words.</summary>
    static string Read(string list)
    {
        byte[] raw = [];
        Files.Retry(() => raw = File.ReadAllBytes(list));
        return ListText.Decode(raw);
    }

    /// <summary>The words other classes have already.</summary>
    static HashSet<string> OtherWords(string meetings, string own)
    {
        var words = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var folder = Path.Combine(meetings, "Vocab");
        if (!Directory.Exists(folder)) return words;
        foreach (var file in Directory.EnumerateFiles(folder, "*.txt").Where(f => !Path.GetFileName(f).StartsWith('_') && !Path.GetFileName(f).StartsWith('.') && !f.Equals(own, StringComparison.OrdinalIgnoreCase)))
        {
            try { if (Read(file) is var text && !ListText.IsNoClass(text)) words.UnionWith(ListText.Terms(text)); }
            catch (Exception e) when (Files.IsBusy(e)) { }
        }
        return words;
    }

    async Task<string> Add(string cls, IReadOnlyList<CourseTerm> terms, CanvasCourse? course, CancellationToken stop)
    {
        await _lists.WaitAsync(stop).ConfigureAwait(false);
        try
        {
            var file = ListFile(_paths.Meetings, cls) ?? throw new CanvasException($"{cls}: no file can have this name.");
            var others = OtherWords(_paths.Meetings, file);
            IReadOnlyList<CourseTerm> fresh = [.. terms.Where(t => !others.Contains(t.Term))];
            var (names, about) = (course?.Names ?? [], course?.Name ?? "");
            if (!File.Exists(file))
            {
                var (list, words) = ListText.Start($"{cls}. Dictionary started on {DateTime.Now:yyyy-MM-dd}.", fresh, names, about);
                Files.WriteWhole(file, list);
                return $"{cls}: {Count(words, "word")}.";
            }
            var text = Read(file);
            if (ListText.IsNoClass(text)) return $"{cls}: a one-off list, left as it is.";
            var (merged, added) = ListText.Merge(text, fresh, names, about);
            if (merged != text) Files.WriteWhole(file, merged);
            return added == 0 ? $"{cls}: already had these words." : $"{cls}: {Count(added, "new word")}.";
        }
        finally { _lists.Release(); }
    }

    public Task<bool> MakeListsAsync() => Do("Reading documents from Canvas…", async stop =>
    {
        var (account, canvas) = Ask();
        using (canvas)
        {
            if (account.Courses.Count == 0) throw new CanvasException("This token sees no classes.");
            var terms = new Dictionary<string, IReadOnlyList<CourseTerm>>();
            for (var i = 0; i < account.Courses.Count; i++)
            {
                var course = account.Courses[i];
                var which = $"{course.ClassName} ({i + 1} of {account.Courses.Count})";
                Set(s => s with { Busy = $"Reading the documents of {which} from Canvas…" });
                await Pull(canvas, course, stop).ConfigureAwait(false);
                var files = CourseFolders.Documents(CourseFolders.Canvas(_paths.Meetings, course.ClassName), MostFiles + MostPages + 1);
                terms[course.ClassName] = CourseTerms.Gather(await Texts(files, [], (n, all) => Set(s => s with { Busy = $"Looking for the words of {which}: document {n} of {all}…" }), stop).ConfigureAwait(false));
            }
            Set(s => s with { Busy = "Writing word lists…" });
            var unique = CourseTerms.Unique(terms);
            List<string> notes = [];
            foreach (var course in account.Courses)
            {
                try { notes.Add(await Add(course.ClassName, unique[course.ClassName], course, stop).ConfigureAwait(false)); }
                catch (Exception e) when (Files.IsBusy(e) || e is CanvasException) { notes.Add($"{course.ClassName}: the word list could not be written ({e.Message})."); }
            }
            return $"{string.Join(" ", notes)} {Count(SavedFiles(), "document")} saved.";
        }
    });

    public Task<string> RefreshAsync(string cls, Action<string>? progress = null) => Task.Run(async () =>
    {
        var stop = _closing.Token;
        var course = CourseOf(Status.Account, cls);
        if (course is not null)
        {
            progress?.Invoke("Reading its documents from Canvas…");
            var (_, canvas) = Ask();
            using (canvas) await Pull(canvas, course, stop).ConfigureAwait(false);
        }
        var (fromCanvas, own) = DocumentsOf(cls);
        var texts = await Texts(fromCanvas, own, (n, all) => progress?.Invoke($"Document {n} of {all}…"), stop).ConfigureAwait(false);
        if (texts.Count == 0)
            throw new CanvasException(fromCanvas.Count + own.Count > 0 ? $"{cls}: its documents have no text Lectern can read."
                : course is not null ? $"{cls}: Canvas shows no documents of this class. Choose a folder with course files here instead."
                : $"{cls}: no documents on this PC. Choose a folder with course files here, or connect Canvas in Settings.");
        return await Add(cls, CourseTerms.Gather(texts), course, stop).ConfigureAwait(false);
    });

    public Task<IReadOnlyList<StartedClass>> StartListsAsync(IReadOnlyList<NewClass> classes, string? meetings = null) => Task.Run<IReadOnlyList<StartedClass>>(async () =>
    {
        var root = meetings ?? _paths.Meetings;
        List<StartedClass> notes = [];
        await _lists.WaitAsync(_closing.Token).ConfigureAwait(false);
        try
        {
            foreach (var one in classes)
            {
                var name = one.Name.Trim();
                try
                {
                    if (ListFile(root, name) is not { } file) { notes.Add(new($"{name}: no file can have this name.", false)); continue; }
                    var own = File.Exists(file) ? ListText.BareNames(Read(file)) : [];
                    if (own is null)
                    {
                        var more = one.OtherNames.Trim().Length + one.Folder.Trim().Length > 0;
                        notes.Add(more ? new($"{name}: already has a word list, so its other names and course files were not added. Add them on the Classes page, or remove the class here.", false)
                            : new($"{name}: already has a word list, left as it is.", true));
                        continue;
                    }
                    var files = one.Folder.Trim().Length == 0 ? [] : CourseFolders.Documents(CourseFolders.Expand(one.Folder), MostOwnFiles);
                    var problem = "";
                    IReadOnlyList<CourseText> texts = [];
                    // The class itself does not depend on its files.
                    try { texts = await Texts([], files, null, _closing.Token).ConfigureAwait(false); }
                    catch (CanvasException e) { problem = $" {e.Message}"; }
                    var terms = CourseTerms.Gather(texts.Select(t => t with { Source = TermSource.Syllabus }), 40);
                    var names = own.Concat(one.OtherNames.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries)).ToList();
                    var (text, words) = ListText.Start($"{name}. Started from course files on {DateTime.Now:yyyy-MM-dd}.", terms, names, sources: one.Folder.Trim());
                    Files.WriteWhole(file, text);
                    notes.Add(new($"{name}: {(one.Folder.Trim().Length == 0 ? "added" : Count(words, "word"))}.{problem}", true));
                }
                // Whatever it was: the classes before it are made, and those after it still can be.
                catch (Exception e) when (e is not OperationCanceledException)
                {
                    Log.Write($"word lists: {e.GetType().Name}: {e.Message}");
                    notes.Add(new($"{name}: the word list could not be written ({e.Message}).", false));
                }
            }
        }
        finally { _lists.Release(); }
        return notes;
    });
}
