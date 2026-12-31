// A Canvas that answers from here, with made-up courses. What Lectern makes of the answers is the real thing.
using System.IO;
using System.Net;
using System.Net.Http;
using Lectern.Core;

namespace Lectern.App.Fakes;

public sealed partial class FakeServices
{
    public const string CanvasAddress = "https://canvas.example.edu", CanvasToken = "sample-token";

    /// <summary>A case sets this to keep Canvas from answering.</summary>
    public TaskCompletionSource? CanvasGate { get; set; }

    partial void AddClasses(bool empty)
    {
        Directory.CreateDirectory(Services.Paths.Engine);
        File.WriteAllText(Path.Combine(Services.Paths.Engine, "models.json"), """
            {"languages": {"cohere": ["de", "en", "es", "fr", "ja"], "qwen": ["en", "sv"]},
             "windows": {"default_fast": "cohere-nano",
                         "fast": [{"id": "cohere-nano", "name": "Cohere Nano", "languages": "cohere"}, {"id": "v2", "name": "Parakeet v2"}],
                         "accurate": [{"id": "cohere2", "name": "Cohere Transcribe 2.0", "languages": "cohere"}, {"id": "qwen3", "name": "Qwen3-ASR", "languages": "qwen"}]}}
            """);
        Services = Services with { Courses = new Courses(Services.Paths, new OpenSecrets(), new TextFiles(), new NoBin(), () => new School(this)) };
    }

    private sealed class OpenSecrets : ISecretKeeper
    {
        public byte[] Protect(byte[] plain) => plain;
        public byte[] Unprotect(byte[] kept) => kept;
    }

    private sealed class NoBin : IRecycleBin
    {
        public void Recycle(IReadOnlyList<string> files) { foreach (var file in files) File.Delete(file); }
    }

    private sealed class TextFiles : IDocumentReader
    {
        public Task<IReadOnlyDictionary<string, string>> ReadAsync(IReadOnlyList<string> files, Action<int>? at, CancellationToken stop) =>
            Task.FromResult<IReadOnlyDictionary<string, string>>(files.ToDictionary(f => f, File.ReadAllText));
    }

    private sealed class School(FakeServices fakes) : HttpMessageHandler
    {
        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage ask, CancellationToken stop)
        {
            if (fakes.CanvasGate is { } gate) await gate.Task;
            if (ask.Headers.Authorization?.Parameter != CanvasToken) return Say("""{"errors": [{"message": "Invalid access token."}]}""", HttpStatusCode.Unauthorized);
            return ask.RequestUri!.AbsolutePath switch
            {
                "/api/v1/users/self" => Say("""{"id": 1, "name": "Sam Sample"}"""),
                "/api/v1/courses" => Say("""
                    [{"id": 1, "name": "Classical Mechanics", "course_code": "PHYS 110"}, {"id": 2, "name": "General Chemistry", "course_code": "CHEM100-01"},
                     {"id": 3, "name": "New Student Orientation and Everything Else You Should Know Before the First Week", "course_code": ""}]
                    """),
                "/api/v1/courses/1" => Say("""{"id": 1, "syllabus_body": "<h1>Rotational kinematics</h1><li>moment of inertia</li><li>free body diagram</li>"}"""),
                "/api/v1/courses/2" => Say("""{"id": 2, "syllabus_body": "<li>stoichiometry</li><li>free body diagram</li>"}"""),
                "/api/v1/courses/3" => Say("""{"id": 3}"""),
                "/api/v1/courses/1/pages" => Say("""[{"url": "week-1"}]"""),
                "/api/v1/courses/1/pages/week-1" => Say("""{"url": "week-1", "body": "<p>parallel axis theorem</p><p>angular momentum</p>"}"""),
                _ => Say("[]"),
            };
        }

        private static HttpResponseMessage Say(string json, HttpStatusCode status = HttpStatusCode.OK) => new(status) { Content = new StringContent(json) };
    }
}
