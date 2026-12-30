using Lectern.Core;
using Xunit;

public sealed class AgentFilesTests : IDisposable
{
    readonly Folders _f = new();
    public void Dispose() => _f.Dispose();

    IReadOnlyDictionary<string, string> Draft => AgentFiles.Read(AgentFiles.Draft(_f.Paths))!;
    IReadOnlyDictionary<string, string> Nightly => AgentFiles.Read(AgentFiles.Nightly(_f.Paths))!;

    [Fact]
    public void ClaudeIsOffUntilTurnedOn()
    {
        AgentFiles.Write(_f.Paths, new());
        foreach (var agent in new[] { Draft, Nightly })
            Assert.Equal(("rules", "0", "pyannote"), (agent["CLASSIFIER"], agent["NOTES"], agent["DIARIZER"]));
        Assert.Equal(("soon", "0", _f.Paths.Meetings), (Draft["TRANSCRIBE_WHEN"], Draft["ONLY_ON_AC"], Draft["MEETINGS_DIR"]));
        Assert.Equal(("1", "7"), (Nightly["NIGHT_START"], Nightly["NIGHT_END"]));

        AgentFiles.Write(_f.Paths, new() { ClaudeSorts = true, ClaudeNotes = true, OnlyOnPower = true, NightStart = 0, NightEnd = 0 });
        Assert.Equal(("haiku", "1", "plugged"), (Draft["CLASSIFIER"], Draft["NOTES"], Draft["TRANSCRIBE_WHEN"]));
        Assert.Equal(("haiku", "1", "0", "0"), (Nightly["CLASSIFIER"], Nightly["NOTES"], Nightly["NIGHT_START"], Nightly["NIGHT_END"]));
    }

    [Fact]
    public void WhatLecternDoesNotManageStays()
    {
        Folders.Put(AgentFiles.Nightly(_f.Paths),
            "﻿{\"EnvironmentVariables\": {\"ACCURATE_HOST\": \"me@gpu-box\", \"SETTLE_SECONDS\": 30, \"DIARIZER\": \"nemotron\"}}");
        AgentFiles.Write(_f.Paths, new());
        Assert.Equal(("me@gpu-box", "30", "nemotron"), (Nightly["ACCURATE_HOST"], Nightly["SETTLE_SECONDS"], Nightly["DIARIZER"]));
        // Every value is text, as the engine expects.
        Assert.Contains("\"SETTLE_SECONDS\": \"30\"", File.ReadAllText(AgentFiles.Nightly(_f.Paths)));
    }

    [Theory]
    [InlineData("{\"EnvironmentVariables\": {\"CLASSIFIER\": \"haiku\"")]
    [InlineData("{\"EnvironmentVariables\": {\"NOTES\": \"0\", \"NOTES\": \"1\"}}")]
    public void ABrokenFileTurnsNothingOn(string broken)
    {
        var file = Folders.Put(AgentFiles.Draft(_f.Paths), broken);
        Assert.Null(AgentFiles.Read(file));
        AgentFiles.Write(_f.Paths, new());
        Assert.Equal(("rules", "0"), (Draft["CLASSIFIER"], Draft["NOTES"]));
        Assert.Equal(broken, File.ReadAllText(Assert.Single(Directory.GetFiles(_f.Paths.Agents(), "*.broken"))));
    }

    [Fact]
    public void TheChoiceOfModels()
    {
        Folders.Put(AgentFiles.ModelChoice(_f.Paths), """{"fast": "v2", "level": "16"}""");
        AgentFiles.Write(_f.Paths, new());   // no draft model chosen yet: the one in the file stays
        var choice = Files.ReadObject(AgentFiles.ModelChoice(_f.Paths))!;
        Assert.Equal(("v2", "off", "16"), ((string)choice["fast"]!, (string)choice["accurate"]!, (string)choice["level"]!));

        AgentFiles.Write(_f.Paths, new() { DraftModel = "110m", AccurateModel = "cohere2" });
        choice = Files.ReadObject(AgentFiles.ModelChoice(_f.Paths))!;
        Assert.Equal(("110m", "cohere2"), ((string)choice["fast"]!, (string)choice["accurate"]!));
    }
}
