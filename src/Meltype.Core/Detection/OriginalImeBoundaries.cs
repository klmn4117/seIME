// SPDX-License-Identifier: GPL-3.0-or-later

using System.Text.RegularExpressions;

namespace Meltype.Detection;

/// <summary>Experimental local evidence. No personal dictionary or generative rewrite.</summary>
internal static class OriginalImeBoundaries
{
    // Require an already recognized English first term, the same stem, a connector and the opposite suffix.
    // In isolation "min" and "site" can be ordinary Japanese readings.
    private static readonly Regex Opposites = new(
        @"(?<stem>[a-z][a-z0-9]{2,18})(?<first>max|min)(?:to|/|,|and)(?<second>\k<stem>(?:max|min))(?=$|[^a-zA-Z0-9]|no|wo|ga|ha|ni|de|to)",
        RegexOptions.CultureInvariant | RegexOptions.IgnoreCase,
        TimeSpan.FromMilliseconds(25));

    // A deliberately small, public technical phrase list. These are candidate alternatives only.
    private static readonly (string Left, string Right)[] Phrases =
    [
        ("mobile", "site"), ("code", "review"), ("access", "token"), ("response", "time"),
        ("unit", "test"), ("disk", "image"), ("build", "cache"), ("data", "frame"), ("log", "file"),
    ];

    // Terms and nearby nominal cues derived from the development papers in ORIGINALIME_PAPER_DEVELOPMENT.md.
    // Only protect an exact whole spelling when a supported Japanese suffix is visibly being typed.
    private static readonly (string Term, string[] Cues)[] TechnicalContexts =
    [
        ("softmin", ["kansuu", "kannsuu", "henkan"]),
        ("softmax", ["kansuu", "kannsuu", "bunrui"]),
        ("LSTM", ["moderu", "bunrui", "wo"]),
        ("FFT", ["kaiseki", "hennkan", "henkan", "arugorizumu"]),
        ("WebAPI", ["sekkei", "shiyou", "rennkei", "renkei"]),
        ("API", ["sekkei", "shiyou", "rennkei", "renkei"]),
        ("JSON", ["keishiki", "foumatto"]),
        ("XML", ["keishiki", "foumatto"]),
    ];

    internal static IReadOnlyList<CompositionSegment>? PaperContext(IReadOnlyList<CompositionSegment> source, RomajiDetector romaji)
    {
        var raw = string.Concat(source.Select(s => s.Raw));
        if (raw.Length > 240) return null;
        var result = source;
        foreach (var (term, cues) in TechnicalContexts)
        {
            for (var index = raw.IndexOf(term, StringComparison.OrdinalIgnoreCase);
                 index >= 0;
                 index = raw.IndexOf(term, index + term.Length, StringComparison.OrdinalIgnoreCase))
            {
                if (!IsStart(raw, index) || !cues.Any(cue => StartsWithCue(raw, index + term.Length, cue)) ||
                    AllEnglish(result, index, index + term.Length)) continue;
                if (ForceEnglish(result, index, term.Length, romaji) is { } preserved) result = preserved;
            }
        }
        return ReferenceEquals(source, result) ? null : result;
    }

    internal static IReadOnlyList<CompositionSegment>? SpaceContext(IReadOnlyList<CompositionSegment> source, RomajiDetector romaji)
    {
        var raw = string.Concat(source.Select(s => s.Raw));
        var result = source;
        foreach (var (start, end) in OriginalImeSpaceModel.Spans(raw, romaji))
            if (!AllEnglish(result, start, end) && ForceEnglish(result, start, end - start, romaji) is { } preserved)
                result = preserved;
        return ReferenceEquals(source, result) ? null : result;
    }

    // The English phrase is attested in Gurnee et al.; robotics papers pair Jacobian with 行列.
    // Do not turn an isolated kana reading or a larger identifier into this term.
    internal static IReadOnlyList<CompositionSegment>? JacobianContext(IReadOnlyList<CompositionSegment> source, RomajiDetector romaji)
    {
        const string term = "jacobian";
        var raw = string.Concat(source.Select(s => s.Raw));
        if (raw.Length > 240) return null;
        var result = source;
        for (int i = raw.IndexOf(term, StringComparison.OrdinalIgnoreCase); i >= 0;
             i = raw.IndexOf(term, i + term.Length, StringComparison.OrdinalIgnoreCase))
        {
            if (!IsStart(raw, i)) continue;
            int end = i + term.Length;
            if (!StartsWithCue(raw, end, "gyouretsu") && !StartsWithCue(raw, end, "gyoretsu") &&
                !StartsWithCue(raw, end, "gyouritu"))
            {
                string? next = new[] { " lens", " matrix" }.FirstOrDefault(s =>
                    raw.AsSpan(end).StartsWith(s, StringComparison.OrdinalIgnoreCase));
                if (next is null) continue;
                end += next.Length;
                if (end < raw.Length && char.IsAsciiLetterOrDigit(raw[end]))
                {
                    var tail = new string(raw[end..].TakeWhile(char.IsAsciiLetterLower).ToArray());
                    if (!new[] { "no", "wo", "ga", "ha", "ni", "de" }.Any(x => tail.StartsWith(x, StringComparison.Ordinal))) continue;
                    // Inspect only the adjacent Japanese onset, not later words such as "shift".
                    var onset = tail[..Math.Min(5, tail.Length)];
                    if (!romaji.AnalyzeFragment(onset).IsValid) continue;
                }
            }
            if (!AllEnglish(result, i, end) && ForceEnglish(result, i, end - i, romaji) is { } preserved)
                result = preserved;
        }
        return ReferenceEquals(source, result) ? null : result;
    }

    private static bool StartsWithCue(string raw, int index, string cue) =>
        raw.AsSpan(index).TrimStart().StartsWith(cue, StringComparison.OrdinalIgnoreCase);

    private static bool IsStart(string raw, int index) =>
        index == 0 || !char.IsAsciiLetterOrDigit(raw[index - 1]) ||
        new[] { "wa", "ha", "de", "to", "no", "ga", "ni", "wo" }.Any(
            suffix => raw.AsSpan(0, index).EndsWith(suffix, StringComparison.OrdinalIgnoreCase));

    /// <summary>Alternative: retain one unrecognized suffix joined to an existing English stem.</summary>
    internal static IReadOnlyList<CompositionSegment>? TechnicalAlternative(IReadOnlyList<CompositionSegment> source, RomajiDetector romaji)
    {
        string[] nouns = ["kansuu", "kannsuu", "shikibetsuki", "moderu", "hennsu", "hensuu", "method", "kaiseki", "suuchi", "teisu", "arugorizumu", "keishiki"];
        var raw = string.Concat(source.Select(s => s.Raw));
        if (TechnicalContexts.Any(entry => raw.Equals(entry.Term, StringComparison.OrdinalIgnoreCase)) &&
            source.Any(s => !s.IsEnglish) && !source.Any(s => s.IsProtected))
            return [new CompositionSegment(true, "", raw)];
        var offset = 0;
        CompositionSegment? previous = null;
        foreach (var current in source)
        {
            if (!current.IsEnglish && previous is { IsEnglish: true, IsProtected: false } latin &&
                latin.Raw.Length >= 2 && latin.Raw.All(char.IsAsciiLetterOrDigit))
            {
                // A short unknown Latin suffix followed by a Japanese technical noun can be a single term.
                for (var length = 2; length <= Math.Min(9, current.Raw.Length); length++)
                {
                    if (!current.Raw[..length].All(char.IsAsciiLetter)) break;
                    if (nouns.Any(noun => StartsWithCue(raw, offset + length, noun)))
                        return ForceEnglish(source, offset, length, romaji);
                }
            }
            previous = current;
            offset += current.Raw.Length;
        }
        return null;
    }

    internal static IReadOnlyList<CompositionSegment>? Apply(IReadOnlyList<CompositionSegment> source, RomajiDetector romaji)
    {
        var raw = string.Concat(source.Select(s => s.Raw));
        if (raw.Length > 240 || !raw.Contains("max", StringComparison.OrdinalIgnoreCase) ||
            !raw.Contains("min", StringComparison.OrdinalIgnoreCase)) return null;
        var result = source;
        var changed = false;
        try
        {
            foreach (Match m in Opposites.Matches(raw))
            {
                var right = m.Groups["second"];
                if (right.Value.EndsWith(m.Groups["first"].Value, StringComparison.OrdinalIgnoreCase)) continue;
                var firstEnd = m.Groups["first"].Index + m.Groups["first"].Length;
                if (!AllEnglish(result, m.Index, firstEnd)) continue;
                if (AllEnglish(result, right.Index, right.Index + right.Length)) continue;
                if (ForceEnglish(result, right.Index, right.Length, romaji) is not { } updated) continue;
                result = updated;
                changed = true;
            }
        }
        catch (RegexMatchTimeoutException) { return null; } // fall back to upstream on a costly input.
        return changed ? result : null;
    }

    internal static IReadOnlyList<CompositionSegment>? PhraseAlternative(IReadOnlyList<CompositionSegment> source)
    {
        // A candidate rather than a default: "mobilesite" can also mean "mobileして".
        var raw = string.Concat(source.Select(s => s.Raw));
        if (source.Any(s => s.IsProtected) || !raw.All(char.IsAsciiLetter) || source.All(s => s.IsEnglish)) return null;
        foreach (var (left, right) in Phrases)
            if (raw.Equals(left + right, StringComparison.OrdinalIgnoreCase) && AllEnglish(source, 0, left.Length))
                return [new CompositionSegment(true, "", raw[..left.Length] + " " + raw[left.Length..])];
        return null;
    }

    private static bool AllEnglish(IReadOnlyList<CompositionSegment> source, int first, int last)
    {
        var start = 0;
        foreach (var segment in source)
        {
            var end = start + segment.Raw.Length;
            if (end > first && start < last && (!segment.IsEnglish || segment.IsProtected)) return false;
            start = end;
        }
        return start >= last;
    }

    private static IReadOnlyList<CompositionSegment>? ForceEnglish(IReadOnlyList<CompositionSegment> source, int first, int length, RomajiDetector romaji)
    {
        var last = first + length;
        List<CompositionSegment> result = [];
        var raw = string.Concat(source.Select(s => s.Raw));
        var start = 0;
        var added = false;
        foreach (var segment in source)
        {
            var end = start + segment.Raw.Length;
            if (end <= first || start >= last) result.Add(segment);
            else
            {
                if (segment.IsProtected) return null;
                if (start < first) result.Add(Slice(segment, segment.Raw[..(first - start)], romaji));
                if (!added) { result.Add(new CompositionSegment(true, "", raw[first..last])); added = true; }
                if (end > last) result.Add(Slice(segment, segment.Raw[(last - start)..], romaji));
            }
            start = end;
        }
        return added ? result : null;
    }

    private static CompositionSegment Slice(CompositionSegment original, string raw, RomajiDetector romaji)
    {
        if (original.IsEnglish) return new(true, "", raw);
        var kana = romaji.ConvertLenient(raw.ToLowerInvariant(), final: true);
        // Keep the base decoder's terminal punctuation role. Internal dots may be literal.
        if (original.Raw.EndsWith(raw, StringComparison.Ordinal) && kana.Length > 0 && original.Kana.Length > 0 &&
            (kana[^1], original.Kana[^1]) is ('.', '。') or (',', '、'))
            kana = kana[..^1] + original.Kana[^1];
        return new(false, kana, raw);
    }
}
