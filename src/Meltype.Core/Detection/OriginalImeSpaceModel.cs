// SPDX-License-Identifier: GPL-3.0-or-later
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Meltype.Detection;

/// <summary>Offline document-frequency model for adjacent Latin words in mixed Japanese text.</summary>
internal sealed partial class OriginalImeSpaceModel
{
    internal sealed record Data(int Schema, Dictionary<string, int> Words, Dictionary<string, int> Pairs, HashSet<string> Japanese);
    private static readonly Lazy<Data?> Model = new(Load);
    private static readonly string[] JapaneseTails =
        ["kansuu", "kannsuu", "gyouretsu", "moderu", "bunseki", "kaiseki", "houshiki", "houhou",
         "wotsuk", "womochi", "woshiyou", "wokak", "woyom", "wosetsu", "wojiss", "wohyoka", "wokurabe",
         "wogakush", "wokento", "wodouny", "wosuru", "tosuru", "nisuru", "nitsui", "nitsuka",
         "desu", "datt", "gaaru", "gami", "gatsuka", "nobun", "nohyoka", "nokekka", "nosettei"];

    [GeneratedRegex("(?<![A-Za-z0-9])[A-Za-z][A-Za-z0-9]{0,35}(?![A-Za-z0-9])", RegexOptions.CultureInvariant)]
    private static partial Regex TokenRegex();

    private static Data? Load()
    {
        var path = Environment.GetEnvironmentVariable("ORIGINALIME_SPACE_MODEL");
        if (string.IsNullOrWhiteSpace(path)) return null;
        try
        {
            var file = new FileInfo(path);
            if (!file.Exists || file.Length is <= 0 or > 8 * 1024 * 1024) return null;
            using var input = file.OpenRead();
            var model = JsonSerializer.Deserialize<Data>(input, new JsonSerializerOptions(JsonSerializerDefaults.Web));
            return model is { Schema: 1, Words.Count: > 0, Pairs.Count: > 0, Japanese.Count: > 0 } ? model : null;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException or ArgumentException)
        {
            return null;
        }
    }

    internal static bool Available => Model.Value is not null;
    internal static IReadOnlyList<(int Start, int End)> Spans(string raw, RomajiDetector romaji) =>
        Model.Value is { } model ? Spans(raw, romaji, model) : [];

    internal static IReadOnlyList<(int Start, int End)> Spans(string raw, RomajiDetector romaji, Data model)
    {
        if (raw.Length > 240 || !raw.Contains(' ')) return [];
        var tokens = TokenRegex().Matches(raw);
        List<(int Start, int End)> spans = [];
        for (var i = 0; i + 1 < tokens.Count; i++)
        {
            var left = tokens[i];
            var right = tokens[i + 1];
            // A typed ASCII space is direct evidence; never insert one or treat a tab as one.
            if (right.Index != left.Index + left.Length + 1 || raw[right.Index - 1] != ' ') continue;
            var l = left.Value.ToLowerInvariant();
            var ld = model.Words.GetValueOrDefault(l);
            if (ld == 0) continue;
            var r = right.Value.ToLowerInvariant();

            int minimum = model.Words.GetValueOrDefault(r) >= 2 ? r.Length : 2;
            for (var n = r.Length; n >= minimum; n--)
            {
                var word = r[..n];
                var rd = model.Words.GetValueOrDefault(word);
                if (rd == 0) continue;
                var suffix = r[n..];
                if (suffix.Length != 0 && !LooksLikeJapaneseTail(suffix, romaji)) continue;
                var pd = model.Pairs.GetValueOrDefault(l + " " + word);
                bool ambiguous = model.Japanese.Contains(l) || model.Japanese.Contains(word);
                bool capitals = char.IsAsciiLetterUpper(left.Value[0]) || char.IsAsciiLetterUpper(right.Value[0]);

                // Repeated mentions in one document count once. Require more evidence for Romanized Japanese.
                bool phrase = pd >= (ambiguous ? 3 : 2) ||
                              pd == 1 && !ambiguous && (capitals || ld >= 3 && rd >= 3);
                bool productive = !ambiguous && l.Length >= 4 && word.Length >= 4 &&
                                  ld >= 4 && rd >= 4 && (suffix.Length == 0 || capitals);
                if (!phrase && !productive) continue;
                var end = right.Index + n;
                if (spans.Count != 0 && spans[^1].End >= left.Index)
                    spans[^1] = (spans[^1].Start, Math.Max(spans[^1].End, end));
                else spans.Add((left.Index, end));
                break;
            }
        }
        foreach (Match token in tokens)
        {
            var start = token.Index;
            var end = token.Index + token.Length;
            bool leftSpace = start > 0 && raw[start - 1] == ' ';
            bool rightSpace = end < raw.Length && raw[end] == ' ';
            if ((!leftSpace && !rightSpace) || spans.Any(s => start < s.End && end > s.Start)) continue;
            var value = token.Value.ToLowerInvariant();
            bool capitals = char.IsAsciiLetterUpper(token.Value[0]);
            for (var n = value.Length; n >= 4; n--)
            {
                var word = value[..n];
                int count = model.Words.GetValueOrDefault(word);
                bool ambiguous = model.Japanese.Contains(word);
                bool tail = n < value.Length && leftSpace && LooksLikeJapaneseTail(value[n..], romaji);
                if (n < value.Length && !tail) continue;
                if (count < (ambiguous ? 12 : capitals ? 2 : 4)) continue;
                // Common English words that also spell Japanese (e.g. "node") need stronger evidence.
                if (ambiguous && !(capitals || tail || start == 0 && rightSpace)) continue;
                spans.Add((start, start + n));
                break;
            }
        }
        spans.Sort((a, b) => a.Start.CompareTo(b.Start));
        return spans;
    }

    private static bool LooksLikeJapaneseTail(string tail, RomajiDetector romaji)
    {
        if (tail.Length is < 3 or > 52 || !JapaneseTails.Any(cue => tail.StartsWith(cue, StringComparison.Ordinal))) return false;
        var kana = romaji.ConvertLenient(tail, final: false);
        // Permit one still-in-progress consonant, not an embedded Latin run or numeric literal.
        return kana.Length >= 2 && kana[..^1].All(c => c is >= '\u3040' and <= '\u30ff') &&
               (kana[^1] is >= '\u3040' and <= '\u30ff' || char.IsAsciiLetterLower(kana[^1]));
    }
}
