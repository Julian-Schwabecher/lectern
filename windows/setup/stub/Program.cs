// A Lectern that only starts, records and quits, the way Setup expects it (Lectern.exe --quit [--save]). What it does
// is in the folder LECTERN_STUB: "recording" is there while it records, "stubborn" when it doesn't want to end.
var folder = Environment.GetEnvironmentVariable("LECTERN_STUB")!;
string At(string name) => Path.Combine(folder, name);

if (args.Contains("--quit"))
{
    File.AppendAllText(At("asked"), string.Join(' ', args) + "\n");
    if (File.Exists(At("stubborn"))) return 1;
    if (File.Exists(At("recording")))
    {
        if (!args.Contains("--save")) return 3;
        File.Move(At("recording"), At("saved"));
    }
    File.WriteAllText(At("quit"), "");
    for (var i = 0; i < 100 && File.Exists(At("running")); i++) Thread.Sleep(100);
    return File.Exists(At("running")) ? 1 : 0;
}

File.WriteAllText(At("running"), "");
while (!File.Exists(At("quit"))) Thread.Sleep(100);
File.Delete(At("quit"));
File.Delete(At("running"));
return 0;
