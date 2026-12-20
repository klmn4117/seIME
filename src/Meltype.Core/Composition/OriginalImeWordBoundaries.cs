// SPDX-License-Identifier: GPL-3.0-or-later
using Meltype.Detection;
using Meltype.Engine;
using Meltype.Rewriting;

namespace Meltype.Composition;

/// <summary>Local alternate word boundaries for explicit seIME conversion; never called by live typing.</summary>
internal static class OriginalImeWordBoundaries
{
    internal sealed record Plan(IReadOnlyList<Clause> Pieces, int Focus, string? Choice = null, Clause? FollowingToReplace = null);
    internal sealed record OfferResult(Clause Focus, string VisibleDefault, bool FixedNavigation = false);

    private static bool Japanese(Clause c) => c is Clause.Japanese &&
        c.Reading.All(ch => ch is >= '\u3041' and <= '\u3096') && c.Reading.Length > 0;
    private static bool Ascii(string? s) => s is { Length: > 0 } && s.All(char.IsAsciiLetter);

    private static string? Read(CompositionEnv env, string raw) =>
        env.Detector.Romaji.AnalyzeFragment(raw.ToLowerInvariant()) is { IsValid: true, Kana.Length: > 0 } r &&
        r.Partial is "" or "n" ? r.Kana + (r.Partial == "n" ? "ん" : "") : null;

    // Only offer a seeded full-span alternative when the entire editable input
    // is exactly one known reading. Never search for substrings in running text.
    internal static OfferResult? OfferSeedWord(CompositionInput input, CompositionEnv env, List<Clause> clauses)
    {
        var typed = CompositionText.Read(input.Text, env);
        var raw = CompositionText.Raw(typed);
        if (raw.Length is < 5 or > 72 || !raw.All(c => char.IsAsciiLetter(c) || c == '-')) return null;
        var reading = CompositionText.AllKana(typed, env, final: true);
        var seed = ClauseCandidates.SeedCandidates(env, reading);
        if (seed.Count == 0 || clauses is [Clause.Japanese j] && j.Reading == reading) return null;
        var original = clauses.ToArray();
        var before = string.Concat(original.Select(c => c.First));
        if (seed.All(s => s == before)) return null;
        var target = new Clause.Japanese(reading, ClauseCandidates.Distinct([before, .. seed]))
            { Raw = raw, OriginalImeWordChoice = true };
        Dictionary<string, Plan> plans = new(StringComparer.Ordinal) { [before] = new(original, 0) };
        foreach (var word in seed) plans.TryAdd(word, new([target], 0, word));
        foreach (var word in ClauseCandidates.WithSeimeKanaForms(env, target, target.Built))
            plans.TryAdd(word, new([target], 0, word));
        return new(Wrap(clauses, 0, original, reading, raw, before, plans), before, FixedNavigation: true);
    }

    internal static OfferResult? Offer(CompositionInput input, CompositionEnv env, List<Clause> clauses)
    {
        var typed = CompositionText.Raw(CompositionText.Read(input.Text, env));
        if (OfferLatinCompound(input, env, clauses, typed) is { } compound) return compound;
        // Only use one bounded local window. Do not join across spaces, punctuation or protected segments.
        for (int i = 0; i + 1 < clauses.Count; i++)
        {
            var (l, r) = (clauses[i], clauses[i + 1]);
            if (!Japanese(l) || !Japanese(r) || !Ascii(l.Raw) || !Ascii(r.Raw) ||
                r.Reading.Length is < 2 or > 7 || !JapaneseLexicon.IsFunctionWord(r.Reading.AsSpan(r.Reading.Length - 1)) ||
                !r.First.EndsWith(r.Reading[^1]) || r.First.Length < 2) continue;
            var raw = l.Raw! + r.Raw!;
            var whole = l.Reading + r.Reading;
            if (raw.Length > 40 || !typed.Contains(raw, StringComparison.Ordinal) || Read(env, raw) != whole) continue;
            var stem = whole[..^1];
            if (JapaneseLexicon.CommonWordCost(stem) is null && !JapaneseLexicon.IsRareWord(stem)) continue;
            var particle = whole[^1..];
            var baseline = l.First + r.First[..^1];
            var wordRaw = Enumerable.Range(1, raw.Length - 1).Reverse().FirstOrDefault(k =>
                Read(env, raw[..k]) == stem && Read(env, raw[k..]) == particle);
            if (wordRaw == 0) continue;
            var before = string.Concat(clauses.Take(i).Select(c => c.First));
            var word = EngineClauses.Convert(env, stem, before, ZenzaiUse.MozcOnly);
            var words = ClauseCandidates.Distinct(word).Where(IsJapaneseWord).ToList();
            if (env.Services.MoreCandidates is { } more)
                words.AddRange(more(stem, env.Deadline).Where(IsJapaneseWord).Take(5));
            var alternatives = words.Distinct(StringComparer.Ordinal).Where(s => s != baseline).Take(4).ToList();
            if (alternatives.Count == 0) continue;
            var original = new[] { l, r };
            var target = new Clause.Japanese(stem, [baseline, .. alternatives]) { Raw = raw[..wordRaw], OriginalImeWordChoice = true };
            var tail = new Clause.Japanese(particle, [particle]) { Raw = raw[wordRaw..] };
            target = Rank(input, env, clauses, i, 2, [target, tail], 0);
            var plans = new Dictionary<string, Plan>(StringComparer.Ordinal);
            foreach (var text in target.Built.Where(s => s != baseline))
                plans.TryAdd(text, new([target, tail], 0, text));
            plans[l.First] = new(original, 0);
            foreach (var text in ClauseCandidates.WithSeimeKanaForms(env, l, l.Built.Take(8).ToArray()))
                plans.TryAdd(text, new(original, 0, text));
            return new(Wrap(clauses, i, original, whole, raw, l.First, plans), l.First);
        }
        for (int i = 1; i < clauses.Count; i++)
        {
            if (!Japanese(clauses[i - 1]) || !Ascii(clauses[i - 1].Raw) ||
                clauses[i] is not Clause.English english || english.Built.Count < 2 ||
                english.Reading is not { Length: >= 3 and <= 10 } word || english.First != word ||
                !word.All(char.IsAsciiLetterLower) || !word.EndsWith('n') ||
                !(WordJudge.IsCommonEnglishWord(word) || env.Detector.Words.IsDictionaryWord(word)) ||
                Read(env, word) is not { } kana) continue;
            var l = clauses[i - 1];
            var raw = l.Raw! + word;
            if (!typed.Contains(raw, StringComparison.Ordinal) || Read(env, raw) != l.Reading + kana) continue;
            var target = new Clause.Japanese(kana, [word, kana]) { Raw = word, OriginalImeWordChoice = true };
            target = Rank(input, env, clauses, i, 1, [target], 0);
            // The English token already has its own boundaries. Keep all neighbours.
            clauses[i] = target;
            return new(target, english.First, FixedNavigation: true);
        }

        for (int i = 0; i < clauses.Count; i++)
        {
            if (clauses[i] is not Clause.Japanese clause || !Japanese(clause) || !Ascii(clause.Raw) ||
                clause.Raw is not { Length: >= 5 and <= 48 } raw || Read(env, raw) != clause.Reading) continue;
            for (int at = 1; at < raw.Length - 3; at++)
            for (int len = Math.Min(10, raw.Length - at - 1); len >= 3; len--)
            {
                var word = raw.Substring(at, len);
                if (!word.EndsWith('n') || !word.All(char.IsAsciiLetterLower) ||
                    !(WordJudge.IsCommonEnglishWord(word) || env.Detector.Words.IsDictionaryWord(word)) ||
                    Read(env, word) is not { } kana || Read(env, raw[..at]) is not { } left ||
                    Read(env, raw[(at + len)..]) is not { } right || left + kana + right != clause.Reading)
                    continue;
                var surfaceAt = clause.First.IndexOf(kana, StringComparison.Ordinal);
                if (surfaceAt <= 0 || surfaceAt + kana.Length >= clause.First.Length ||
                    clause.First.LastIndexOf(kana, StringComparison.Ordinal) != surfaceAt) continue;
                var l = new Clause.Japanese(left, [clause.First[..surfaceAt]]) { Raw = raw[..at] };
                var t = new Clause.Japanese(right, [clause.First[(surfaceAt + kana.Length)..]]) { Raw = raw[(at + len)..] };
                var target = new Clause.Japanese(kana, [kana, word]) { Raw = word, OriginalImeWordChoice = true };
                target = Rank(input, env, clauses, i, 1, [l, target, t], 1);
                // The displayed text is unchanged; only the active candidate span
                // and left/right navigation are split before the user makes a choice.
                clauses.RemoveAt(i);
                clauses.InsertRange(i, [l, target, t]);
                return new(target, kana, FixedNavigation: true);
            }
        }
        return null;
    }

    // A conservative extra refinement for inflected verbs with kana suffixes.
    // Surface and reading must align, and an inflected stem must be in the
    // local lexicon. Keep ordinary nouns and uncertain spans at Mozc boundaries.
    internal static bool RefineJapaneseVerbBoundaries(CompositionInput input, CompositionEnv env, List<Clause> clauses)
    {
        var changed = false;
        var typed = CompositionText.Raw(CompositionText.Read(input.Text, env));
        for (var i = clauses.Count - 1; i >= 0; i--)
        {
            if (clauses[i] is not Clause.Japanese clause || !Japanese(clause)) continue;
            var raw = clause.Raw ?? (clauses.Count == 1 ? typed : "");
            if (!Ascii(raw) || raw.Length > 42 || Read(env, raw) != clause.Reading) continue;
            var reading = clause.Reading;
            var suffix = VerbEndings.FirstOrDefault(e => reading.EndsWith(e, StringComparison.Ordinal) &&
                clause.First.EndsWith(e, StringComparison.Ordinal) && reading.Length > e.Length &&
                clause.First.Length > e.Length);
            if (suffix is null) continue;
            var stemReading = reading[..^suffix.Length];
            var stemText = clause.First[..^suffix.Length];
            var leadingDe = stemReading.Length > 2 && stemReading.StartsWith('で') &&
                (stemText.StartsWith('で') || i == 0 && stemText.StartsWith('出')) &&
                JapaneseLexicon.IsInflectedForWordSelection(stemReading[1..]);
            var body = leadingDe ? stemReading[1..] : stemReading;
            if (!JapaneseLexicon.IsInflectedForWordSelection(body)) continue;

            var words = leadingDe ? new List<string> { "で", body } : new List<string> { body };
            var surfaces = leadingDe ? new List<string> { "で", stemText[1..] } : new List<string> { stemText };
            if (leadingDe && stemText[0] == '出')
            {
                var convertedStem = EngineClauses.Convert(env, body, null, ZenzaiUse.MozcOnly);
                if (convertedStem != stemText[1..] &&
                    env.Services.MoreCandidates?.Invoke(body, env.Deadline).Contains(stemText[1..]) != true &&
                    !EngineClauses.ConvertJapaneseSegment(input, env, body, false, "", ZenzaiUse.MozcOnly)
                        .Any(c => c.First == stemText[1..] || c is Clause.Japanese j && j.EngineCandidates?.Contains(stemText[1..]) == true))
                    continue; // Do not guess how to split a kanji compound.
            }
            words.Add("たい");
            surfaces.Add("たい");
            if (suffix.Length > 2)
            {
                words.Add(suffix[2..]);
                surfaces.Add(suffix[2..]);
            }
            var parts = new List<Clause>();
            var at = 0;
            for (int n = 0; n < words.Count; n++)
            {
                var word = words[n];
                var stop = Enumerable.Range(at + 1, raw.Length - at)
                    .Reverse().FirstOrDefault(k => Read(env, raw[at..k]) == word &&
                        (n == words.Count - 1 ? k == raw.Length : Read(env, raw[k..]) == string.Concat(words.Skip(n + 1))));
                if (stop == 0) break;
                var list = leadingDe && n == 0 && stemText[0] == '出'
                    ? ClauseCandidates.Distinct(surfaces[n], "出")
                    : ClauseCandidates.Distinct(surfaces[n], word);
                parts.Add(new Clause.Japanese(word, list) { Raw = raw[at..stop] });
                at = stop;
            }
            if (parts.Count != words.Count || at != raw.Length) continue;
            clauses.RemoveAt(i);
            clauses.InsertRange(i, parts);
            changed = true;
        }
        return changed;
    }

    private static readonly string[] VerbEndings = ["たいのに", "たいけれど", "たいけど", "たいので", "たいから", "たいなら", "たい"];

    private static bool KnownEnglish(string word, CompositionEnv env) =>
        WordJudge.IsCommonEnglishWord(word) || env.Detector.Words.IsDictionaryWord(word);

    internal static OfferResult? OfferCompoundAlternative(CompositionInput input, CompositionEnv env, List<Clause> clauses) =>
        OfferLatinCompound(input, env, clauses, CompositionText.Raw(CompositionText.Read(input.Text, env)), normalizeTrailingN: true);

    private static OfferResult? OfferLatinCompound(CompositionInput input, CompositionEnv env, List<Clause> clauses, string typed, bool normalizeTrailingN = false)
    {
        for (var i = 0; i + 1 < clauses.Count; i++)
        {
            if (clauses[i] is not Clause.English { First: var word } source || source.Reading != word ||
                word.Length is < 3 or > 26 || !word.All(char.IsAsciiLetterLower) ||
                clauses[i + 1] is not Clause.Japanese following || !Japanese(following) ||
                following.Raw is not { Length: > 0 } tailRaw || !Ascii(tailRaw) ||
                word.Length + tailRaw.Length > 42 || !typed.Contains(word + tailRaw, StringComparison.Ordinal) ||
                Read(env, tailRaw) != following.Reading) continue;

            // Try lexical splits of the actual letters. There are no product-specific
            // spellings here; unreadable suffixes and arbitrary nonwords are excluded.
            var separatePrefix = i > 0 && clauses[i - 1] is Clause.English previous &&
                previous.First == previous.Reading && previous.Reading.Length >= 3 &&
                Ascii(previous.Reading) && KnownEnglish(previous.Reading, env) &&
                typed.Contains(previous.Reading + word + tailRaw, StringComparison.Ordinal);
            var start = separatePrefix ? 0 : word.Length - 3;
            var stop = separatePrefix ? 0 : Math.Max(3, word.Length - 8);
            for (var cut = start; cut >= stop; cut--)
            {
                var prefix = word[..cut];
                var suffix = word[cut..];
                if ((!separatePrefix && !KnownEnglish(prefix, env)) || Read(env, suffix) is not { } kana) continue;
                var syllables = kana + following.Reading;
                if (Read(env, suffix + tailRaw) != syllables) continue;
                var first = separatePrefix ? null : new Clause.English(prefix,
                    ClauseCandidates.Distinct([prefix, .. ClauseCandidates.EnglishCandidates(env, RewriteRules.Word(prefix, env.Rewriting))])) { Raw = prefix };
                var spelling = normalizeTrailingN && suffix.EndsWith("nn", StringComparison.Ordinal) && Read(env, suffix[..^1]) == kana
                    ? suffix[..^1] : suffix;
                var original = new Clause.English(suffix, ClauseCandidates.Distinct(spelling, suffix)) { Raw = suffix };
                var leftContext = string.Concat(clauses.Take(i).Select(c => c.First)) + prefix;
                var standalone = EngineClauses.Convert(env, kana, leftContext, ZenzaiUse.MozcOnly);
                var joined = EngineClauses.ConvertJapaneseSegment(input, env, syllables, false, leftContext, ZenzaiUse.MozcOnly);
                // Also accept real words from Mozc that are absent in the common
                // reading lexicon, including a stem that begins a recognised compound.
                if (JapaneseLexicon.CommonWordCost(kana) is null && !JapaneseLexicon.IsRareWord(kana) &&
                    !IsJapaneseWord(standalone) && !(joined.Count >= 2 && IsJapaneseWord(joined[0].First) &&
                        joined[0].Reading.Length > kana.Length &&
                        (JapaneseLexicon.CommonWordCost(joined[0].Reading) is not null || JapaneseLexicon.IsRareWord(joined[0].Reading))))
                    continue;
                // Re-read the focused raw span even if live conversion kept it in English.
                // A top-1 conversion can be kana; the full exact-reading lookup still has kanji.
                var exact = ClauseCandidates.CandidateList(env, kana, null, standalone)
                    .Concat(env.Services.MoreCandidates?.Invoke(kana, env.Deadline) ?? [])
                    .Where(IsJapaneseWord).Distinct(StringComparer.Ordinal).Take(4);
                var stem = new Clause.Japanese(kana, ClauseCandidates.Distinct([spelling, .. exact, kana, CompositionText.ToKatakana(kana), CompositionText.ToHalfWidthKatakana(CompositionText.ToKatakana(kana)), suffix]))
                    { Raw = suffix, OriginalImeWordChoice = true };

                // Rank with the true retained neighbours, not with the composite
                // English spelling or display labels as a training key.
                var contextClauses = clauses.ToList();
                var at = i;
                if (first is not null)
                {
                    contextClauses[i] = first;
                    contextClauses.Insert(++at, original);
                }
                else contextClauses[i] = original;
                stem = Rank(input, env, contextClauses, at, 1, [stem], 0);
                var plans = new Dictionary<string, Plan>(StringComparer.Ordinal);
                // Kana width forms are a surface option, so also make them legal
                // on the replacement clause without making them language evidence.
                var stemForms = ClauseCandidates.WithSeimeKanaForms(env, stem, stem.Built);
                stem = stem with { Built = stemForms };
                foreach (var choice in stemForms)
                    plans[choice] = new([stem], 0, choice);

                if (joined.Count >= 2 && joined[0] is Clause.Japanese initial &&
                    initial.Reading.Length > kana.Length && IsJapaneseWord(initial.First) &&
                    string.Concat(joined.Select(c => c.Reading)) == syllables)
                {
                    var rest = string.Concat(joined.Skip(1).Select(c => c.First));
                    var raw = suffix + tailRaw;
                    // Keep the unaffected suffix exactly as it was shown. If the model
                    // changes it or we cannot align the keys, omit the spanning choice.
                    var split = Enumerable.Range(1, raw.Length - 1).Reverse().FirstOrDefault(k =>
                        Read(env, raw[..k]) == initial.Reading && Read(env, raw[k..]) == syllables[initial.Reading.Length..]);
                    if (split > 0 && rest.Length > 0 && following.First.EndsWith(rest, StringComparison.Ordinal))
                    {
                        var baseline = suffix + following.First[..^rest.Length];
                        var bridge = new Clause.Japanese(initial.Reading, ClauseCandidates.Distinct(baseline, initial.First))
                            { Raw = raw[..split], OriginalImeWordChoice = true };
                        var restClause = new Clause.Japanese(syllables[initial.Reading.Length..], [rest]) { Raw = raw[split..] };
                        bridge = Rank(input, env, contextClauses, at, 2, [bridge, restClause], 0);
                        var plan = new Plan([bridge, restClause], 0, initial.First, following);
                        if (!plans.ContainsKey(initial.First))
                        {
                            // The alternative reading should be visible at first focus, not
                            // pushed to later pages behind script and width variants.
                            var top = bridge.First == initial.First ? initial.First : plans.Keys.First();
                            var ranked = new Dictionary<string, Plan>(StringComparer.Ordinal) { [top] = top == initial.First ? plan : plans[top] };
                            ranked.TryAdd(initial.First, plan);
                            foreach (var entry in plans) ranked.TryAdd(entry.Key, entry.Value);
                            plans = ranked;
                        }
                    }
                }

                clauses[i] = first ?? original;
                if (first is not null) clauses.Insert(at, original);
                var focus = Wrap(clauses, at, [original], kana, suffix, spelling, plans);
                return new(focus, spelling, FixedNavigation: true);
            }
        }
        return null;
    }

    internal static bool KeepsPreviousSpelling(List<Clause> clauses, Clause focus, string original)
    {
        if (focus is not Clause.Rewritten { WordBoundaryPlans: { } plans }) return false;
        var i = clauses.IndexOf(focus);
        return plans.Values.Any(plan => plan.FollowingToReplace is not null &&
            string.Concat(clauses.Take(i).Select(c => c.First)) +
            string.Concat(plan.Pieces.Select((piece, n) => n == plan.Focus ? plan.Choice ?? piece.First : piece.First)) +
            string.Concat(clauses.Skip(i + 2).Select(c => c.First)) == original);
    }

    private static bool IsJapaneseWord(string? word) => word is { Length: > 0 and <= 16 } &&
        word.Any(c => c is >= '\u3400' and <= '\u9fff') &&
        word.All(c => c is >= '\u3041' and <= '\u30ff' or >= '\u3400' and <= '\u9fff');

    private static Clause.Japanese Rank(CompositionInput input, CompositionEnv env, List<Clause> clauses, int index, int count,
        IReadOnlyList<Clause> parts, int focus)
    {
        var local = clauses.Take(index).Concat(parts).Concat(clauses.Skip(index + count)).ToList();
        return (Clause.Japanese)OriginalImeCorrectionPolicy.RankConversion(input, env, local)[index + focus];
    }

    private static Clause.Rewritten Wrap(List<Clause> clauses, int index, IReadOnlyList<Clause> original, string reading, string raw,
        string visibleDefault, Dictionary<string, Plan> plans)
    {
        // The list contains only word surfaces. The unselected composition still
        // renders the original pieces; choosing a word applies that word's plan.
        var wrapper = new Clause.Rewritten(reading, [.. plans.Keys], original, InEnglish: false)
        { Raw = raw, WordBoundaryPlans = plans, WordBoundaryDefault = visibleDefault };
        clauses.RemoveRange(index, original.Count);
        clauses.Insert(index, wrapper);
        return wrapper;
    }

    internal static bool IsPlan(Clause clause, string label) =>
        clause is Clause.Rewritten r && r.WordBoundaryPlans?.ContainsKey(label) == true;

    // Moving the candidate cursor must not replace the candidate list. The
    // display can project the active plan, while the original spans stay editable.
    internal static Conversion? Preview(Conversion conversion, string label)
    {
        var selected = conversion.SelectedClause;
        if (selected.Clause is not Clause.Rewritten wrapper || !IsPlan(wrapper, label)) return null;
        return conversion.WithEdit(wrapper, selected.Edit with
        {
            Choice = label,
            Changed = label != wrapper.WordBoundaryDefault,
        });
    }

    internal static Conversion ApplyPreview(Conversion conversion)
    {
        var selected = conversion.SelectedClause;
        return selected.Changed && selected.Edit.Choice is { } label
            ? Select(conversion, label) ?? conversion
            : conversion;
    }

    internal static Conversion? Select(Conversion conversion, string label)
    {
        if (conversion.SelectedClause.Clause is not Clause.Rewritten wrapper ||
            wrapper.WordBoundaryPlans is null || !wrapper.WordBoundaryPlans.TryGetValue(label, out var plan)) return null;
        var selected = conversion.Selected;
        var end = selected + 1;
        if (plan.FollowingToReplace is { } next)
        {
            // A neighbouring clause may have been manually resized or selected.
            // Never consume it unless the exact source clause is still untouched.
            if (end >= conversion.Clauses.Count || !ReferenceEquals(next, conversion.Clauses[end]) || conversion.Chosen(end).Changed)
                return conversion;
            end++;
        }
        var clauses = conversion.Clauses.Take(selected).Concat(plan.Pieces).Concat(conversion.Clauses.Skip(end)).ToArray();
        var edit = conversion.Edits with { Selected = selected + plan.Focus, Resized = true, Clauses = conversion.Edits.Clauses.Remove(wrapper) };
        var result = conversion with { Clauses = clauses, Edits = edit, Expansions = conversion.Expansions.Remove(wrapper) };
        if (plan.Choice is not { } choice) return result;
        var target = plan.Pieces[plan.Focus];
        return result.WithEdit(target, ClauseEdit.None with { Choice = choice, Changed = true });
    }
}
