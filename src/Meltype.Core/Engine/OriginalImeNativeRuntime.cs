// SPDX-License-Identifier: GPL-3.0-or-later

using Meltype.Composition;
using Meltype.Config;
using Meltype.Detection;
using Meltype.Dictionary;
using Meltype.Ime;
using Meltype.Learning;

namespace Meltype.Engine;

/// <summary>Fixed, offline conversion host for the separate OriginalIME TSF profile.</summary>
public sealed class OriginalImeNativeRuntime : IDisposable
{
    private readonly MozcConverter mozc;
    private readonly Settings settings;
    private readonly SessionParts parts;
    private readonly OriginalImeCorrections? corrections;
    private readonly OriginalImeSemanticWorker? semantic;

    public OriginalImeNativeRuntime(string helperPath, string profilePath, bool correctionTrial)
        : this(helperPath, profilePath, correctionTrial, includeSeimeSeed: true) { }

    public OriginalImeNativeRuntime(string helperPath, string profilePath, bool correctionTrial, bool includeSeimeSeed)
    {
        var modelPath = Environment.GetEnvironmentVariable("ORIGINALIME_SPACE_MODEL");
        var useSpaceModel = !string.IsNullOrWhiteSpace(modelPath);
        if (useSpaceModel && (!Path.IsPathFullyQualified(modelPath!) ||
            modelPath!.StartsWith(@"\", StringComparison.Ordinal) ||
            new DriveInfo(Path.GetPathRoot(modelPath)!).DriveType != DriveType.Fixed))
            throw new InvalidOperationException("The optional space model must use a local drive.");
        if (useSpaceModel && !OriginalImeSpaceModel.Available)
            throw new InvalidOperationException("The optional local OriginalIME space model could not be loaded.");
        // No global runtime/config loading, background data refresh, Zenzai, or legacy learning.
        settings = new Settings
        {
            Mode = InputMode.Tsf, Enabled = true, OriginalImeTechnicalText = true,
            OriginalImeBoundaryExperiment = true, OriginalImePaperContext = true,
            OriginalImeSpaceContext = useSpaceModel, OriginalImeStabilityTrial = true,
            OriginalImeRawEditing = true,
            LearningEnabled = false, AutoCorrectAfterCommit = false, DirectModeAutoDetect = false,
            UseZenzai = false, AutoUpdate = false, ClipboardCandidates = false, NowPlayingCandidates = false,
            FileLog = false, LogTypedText = false, KeyCount = KeyCountMode.Off, GitHubRepository = "",
            ToggleShortcuts = [],
        };
        var detector = CompositionDetector.CreateDefault();
        semantic = correctionTrial ? OriginalImeSemanticWorker.FindNear(helperPath) : null;
        corrections = correctionTrial ? new OriginalImeCorrections(Path.Combine(profilePath, "corrections.json"), semantic) : null;
        var helper = new MozcHelperProcess(helperPath, Path.Combine(profilePath, "mozc"));
        if (!helper.Start())
        {
            helper.Dispose();
            throw new InvalidOperationException("The bundled local Mozc converter did not start.");
        }
        mozc = new MozcConverter(helper);
        var converter = new HybridConverter(mozc);
        parts = new SessionParts(detector, converter, new CompositionServices
        {
            Candidates = CandidateDictionary.Load(null, includeSeimeSeed),
            ContextRules = ContextRules.Load(null),
            Lexicon = JapaneseLexicon.Load(detector.Romaji),
            MoreCandidates = converter.Candidates,
            OriginalImeCorrections = corrections,
            OriginalImeSymbolWidths = correctionTrial ? new OriginalImeCorrections(Path.Combine(profilePath, "symbol-widths.json")) : null,
        })
        {
            ReadingOf = converter.Reading,
            LateResults = () => true,
        };
    }

    public SnippetStore Snippets { get; } = new(null);
    public bool CorrectionTrial => corrections is not null;
    public bool HasCorrectionError => corrections?.LastError is not null;
    public ImeHost CreateHost(IImeEnvironment environment) => new(environment, parts, () => settings);
    public event Action? ConversionReady
    {
        add { mozc.ResultReady += value; if (semantic is not null) semantic.ResultReady += value; }
        remove { mozc.ResultReady -= value; if (semantic is not null) semantic.ResultReady -= value; }
    }
    public void Dispose()
    {
        semantic?.Dispose();
        mozc.Dispose();
    }
}
