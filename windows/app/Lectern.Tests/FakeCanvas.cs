using System.Net;
using System.Net.Sockets;
using System.Text;

/// <summary>A Canvas on this computer, with the courses of app/testdata/canvas. Asked: every path with the token it came with.</summary>
sealed class FakeCanvas : IDisposable
{
    public const string Token = "test-token";
    readonly TcpListener _listener = new(IPAddress.Loopback, 0);
    readonly string _data = Path.Combine(ScheduleTestFolder.TestData, "canvas");
    public readonly List<(string Path, string? Token)> Asked = [];
    public readonly Dictionary<string, (string Kind, string Body, string Headers, int Status)> Answers = [];
    /// <summary>Another server, where the files lie.</summary>
    public readonly FakeCanvas? Store;

    public string Address => $"http://127.0.0.1:{((IPEndPoint)_listener.LocalEndpoint).Port}";

    public FakeCanvas(bool store = true)
    {
        _listener.Start();
        _ = Accept();
        if (!store) return;
        Store = new(store: false);
        string Data(string name) => File.ReadAllText(Path.Combine(_data, name)).ReplaceLineEndings("\n");
        Answer("/api/v1/users/self", """{"id": 7, "name": "Ada Lovelace"}""");
        Answer("/api/v1/courses", """
            [{"id": 101, "name": "Classical Mechanics", "course_code": "PHYS110", "workflow_state": "available"},
             {"id": 103, "name": "Old Seminar", "course_code": "HIST900", "workflow_state": "completed"}]
            """, $"Link: <{Address}/api/v1/courses/more>; rel=\"next\", <{Address}/api/v1/courses>; rel=\"first\"\r\n");
        Answer("/api/v1/courses/more", """[{"id": 102, "name": "General Chemistry", "course_code": "CHEM 100-01", "workflow_state": "available"}]""");
        Answer("/api/v1/courses/101", new System.Text.Json.Nodes.JsonObject { ["id"] = 101, ["syllabus_body"] = Data("phys-syllabus.html") }.ToJsonString());
        Answer("/api/v1/courses/102", new System.Text.Json.Nodes.JsonObject { ["id"] = 102, ["syllabus_body"] = Data("chem-syllabus.html") }.ToJsonString());
        Answer("/api/v1/courses/101/files", $$"""
            [{"id": 1, "display_name": "week-1.txt", "content-type": "text/plain", "size": 80, "url": "{{Address}}/files/1"},
             {"id": 2, "display_name": "lecture.mp4", "content-type": "video/mp4", "size": 80, "url": "{{Address}}/files/2"},
             {"id": 3, "display_name": "..\\..\\week-1.txt", "content-type": "text/plain", "size": 80, "url": "{{Address}}/files/1"},
             {"id": 4, "display_name": "gone.txt", "content-type": "text/plain", "size": 80, "url": "{{Address}}/files/4"}]
            """);
        Answer("/api/v1/courses/102/files", """{"message": "user not authorized to perform that action"}""", status: 403);
        Answer("/api/v1/courses/101/pages", "[]");
        Answer("/api/v1/courses/102/pages", """[{"url": "week-1", "title": "Week 1"}]""");
        Answer("/api/v1/courses/102/pages/week-1", new System.Text.Json.Nodes.JsonObject { ["url"] = "week-1", ["body"] = Data("chem-page.html") }.ToJsonString());
        Answer("/files/1", "", $"Location: {Store.Address}/kept/1?sig=abc\r\n", 302);
        Store.Answer("/kept/1", Data("phys-week.txt"));
    }

    public void Answer(string path, string body, string headers = "", int status = 200) => Answers[path] = ("application/json", body, headers, status);

    public void Dispose() { _listener.Stop(); Store?.Dispose(); }

    async Task Accept()
    {
        try { while (true) _ = Serve(await _listener.AcceptTcpClientAsync()); }
        catch (Exception e) when (e is SocketException or ObjectDisposedException) { }
    }

    async Task Serve(TcpClient client)
    {
        using (client)
        using (var stream = client.GetStream())
        using (var reader = new StreamReader(stream))
        {
            var path = (await reader.ReadLineAsync() ?? "").Split(' ') is [_, var asked, ..] ? asked.Split('?')[0] : "";
            string? token = null;
            while (await reader.ReadLineAsync() is { Length: > 0 } line)
                if (line.StartsWith("Authorization:", StringComparison.OrdinalIgnoreCase)) token = line["Authorization:".Length..].Trim();
            lock (Asked) Asked.Add((path, token));
            var (kind, body, headers, status) = Store is not null && token != $"Bearer {Token}" ? ("application/json", """{"errors": [{"message": "Invalid access token."}]}""", "", 401)
                : Answers.GetValueOrDefault(path, ("application/json", """{"message": "not found"}""", "", 404));
            var data = Encoding.UTF8.GetBytes(body);
            await stream.WriteAsync(Encoding.ASCII.GetBytes($"HTTP/1.1 {status} x\r\nContent-Type: {kind}\r\nContent-Length: {data.Length}\r\nConnection: close\r\n{headers}\r\n"));
            await stream.WriteAsync(data);
        }
    }
}
