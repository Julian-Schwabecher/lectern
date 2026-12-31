using Lectern.Core;

namespace Lectern.Windows;

public sealed partial class LecternServices
{
    Courses? _courses;

    partial void StartClasses()
    {
        var paths = Services.Paths;
        _courses = new Courses(paths, new UserSecrets(), new EngineDocuments(paths, _children), new RecycleBin());
        Services = Services with { Courses = _courses };
    }

    partial void StopClasses() => _courses?.Dispose();
}
