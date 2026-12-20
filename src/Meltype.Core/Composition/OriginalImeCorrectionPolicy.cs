// SPDX-License-Identifier: GPL-3.0-or-later
using Meltype.Learning;

namespace Meltype.Composition;

/// <summary>Opt-in Japanese candidate corrections; the preview injects its own isolated store.</summary>
internal static class OriginalImeCorrectionPolicy
{
    private const int Window = 32;

    private static OriginalImeCorrections? Eligible(CompositionInput input, CompositionEnv env) =>
        env.Settings.Enabled && env.Settings.OriginalImeTechnicalText &&
        env.Services.OriginalImeCorrections is { Enabled: true } active &&
        !CompositionLifecycle.IsPrivate(input, env) && !input.Learning.EscReverted &&
        input.Reconversion is null && input.Text.Mode == DisplayMode.Auto && input.Text.Caret is null &&
        !input.Text.Options.KanaInput ? active : null;

    internal static bool CanRank(CompositionInput input, CompositionEnv env) => Eligible(input, env) is { Count: > 0 };

    private static bool JapaneseCandidate(string candidate) =>
        candidate.Length <= 32 && candidate.Any(c => c is >= '\u3400' and <= '\u9fff');

    private static bool Candidate(Clause.Japanese clause, string text) => JapaneseCandidate(text) ||
        clause.OriginalImeWordChoice && (text == clause.Reading || text == clause.Raw);

    private static (string Left, string Right) ContextAt(string text, int at, int len, TextContext field)
    {
        var left = (field.PrecedingText ?? "") + text[..at];
        var right = text[(at + len)..] + (field.FollowingText ?? "");
        return (left.Length > Window ? left[^Window..] : left, right.Length > Window ? right[..Window] : right);
    }

    // The semantic model receives only the IME's own current composition,
    // with the disputed word omitted. Do not give it the editor's surrounding text.
    private static string? SemanticContext(string text, int at, int len)
    {
        var left = text[Math.Max(0, at - 96)..at];
        var right = text[(at + len)..Math.Min(text.Length, at + len + 96)];
        if (left.Trim().Length + right.Trim().Length < 8) return null;
        return (left + " " + right).Trim();
    }

    // Called only by a deliberate confirm key, after the conversion UI has tracked a different candidate.
    internal static void Record(CompositionInput input, CompositionEnv env, IReadOnlyList<ChosenClause> clauses)
    {
        if (Eligible(input, env) is not { } corrections || !clauses.Any(c => c.Changed)) return;
        var joined = string.Concat(clauses.Select(c => c.Text));
        var field = env.Context();
        int offset = 0;
        foreach (var choice in clauses)
        {
            var chosen = choice.Text;
            if (choice.Clause is Clause.Japanese japanese && choice.Changed &&
                choice.Edit.Choice == chosen && choice.Listed.Count > 0 &&
                choice.Listed[0] is var original && original != chosen &&
                Candidate(japanese, original) && Candidate(japanese, chosen) &&
                choice.Listed.Contains(chosen) && !choice.NotLearned.Contains(chosen) && !choice.Translations.Contains(chosen))
            {
                var (left, right) = ContextAt(joined, offset, chosen.Length, field);
                // Only suppress a first candidate we can trace back to our own
                // learning preference; do not treat ordinary navigation as a veto.
                var rankedFrom = japanese.OriginalImePromoted == original ? japanese.OriginalImeRankedFrom : null;
                corrections.Teach(choice.Reading, original, chosen, left, right, rankedFrom, SemanticContext(joined, offset, chosen.Length));
            }
            offset += chosen.Length;
        }
    }

    internal static List<Clause> RankConversion(CompositionInput input, CompositionEnv env, List<Clause> clauses)
    {
        if (Eligible(input, env) is not { Count: > 0 } corrections) return clauses;
        var joined = string.Concat(clauses.Select(c => c.First));
        var field = env.Context();
        int at = 0;
        for (int i = 0; i < clauses.Count; i++)
        {
            var clause = clauses[i];
            var first = clause.First;
            if (clause is Clause.Japanese j && Candidate(j, first))
            {
                var (left, right) = ContextAt(joined, at, first.Length, field);
                var current = j.Built.Concat(j.EngineCandidates ?? []).Where(c => Candidate(j, c)).Distinct(StringComparer.Ordinal);
                if (corrections.Prefer(j.Reading, first, current, left, right, SemanticContext(joined, at, first.Length)) is { } winner)
                    clauses[i] = Prefer(j, first, winner);
            }
            at += first.Length;
        }
        return clauses;
    }

    internal static IReadOnlyList<TypingClause> RankLive(CompositionInput input, CompositionEnv env, IReadOnlyList<TypingClause> clauses)
    {
        if (Eligible(input, env) is not { Count: > 0 } corrections) return clauses;
        var shown = clauses.Select(c => c.Shown.Text).ToArray();
        var joined = string.Concat(shown);
        var field = env.Context();
        TypingClause[]? ranked = null;
        int at = 0;
        for (int i = 0; i < clauses.Count; i++)
        {
            if (clauses[i] is TypingClause.Converted { Clause: { } j } c && JapaneseCandidate(c.Text))
            {
                var (left, right) = ContextAt(joined, at, shown[i].Length, field);
                var current = j.Built.Concat(j.EngineCandidates ?? [])
                    .Concat(env.Services.Candidates?.LookupWords(c.Reading) ?? []).Where(JapaneseCandidate).Distinct(StringComparer.Ordinal);
                if (corrections.Prefer(c.Reading, c.Text, current, left, right, SemanticContext(joined, at, shown[i].Length)) is { } winner)
                {
                    ranked ??= clauses.ToArray();
                    ranked[i] = c with { Text = winner, Clause = Prefer(j, c.Text, winner) };
                }
            }
            at += shown[i].Length;
        }
        return ranked ?? clauses;
    }

    private static Clause.Japanese Prefer(Clause.Japanese clause, string before, string after) =>
        (Clause.Japanese)ClauseCandidates.Prefer(clause, after) with
        {
            OriginalImeRankedFrom = clause.OriginalImeRankedFrom ?? before,
            OriginalImePromoted = after,
        };
}
