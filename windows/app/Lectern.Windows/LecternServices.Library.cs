namespace Lectern.Windows;

public sealed partial class LecternServices
{
    Spelling? _spelling;

    partial void StartLibrary()
    {
        _spelling = new Spelling();
        Services = Services with { Spelling = _spelling };
    }

    partial void StopLibrary() => _spelling?.Dispose();
}
