// SPDX-License-Identifier: GPL-3.0-or-later

namespace Meltype.Notation;

/// <summary>
/// OriginalIME's commit-time comma/period policy. Preserve protected text and leave
/// internal ASCII dots (potential file names, versions or method calls) to upstream.
/// Never inspect previous documents or turn the prior key being Space into a language mode.
/// </summary>
internal static class OriginalImePunctuation
{
    internal static ComposedText Apply(ComposedText text, string typed, bool addEnglishSpace = true)
    {
        if (typed.IndexOfAny([',', '.']) < 0) return text;
        List<ComposedText> parts = [];
        var hasJapanese = false;
        var hasLatin = false;
        var offset = 0;
        foreach (var span in text.Spans)
        {
            if (span.Kind == SpanKind.Protected)
            {
                parts.Add(ComposedText.Of(span.Kind, span.Text));
                offset += span.Text.Length;
                continue;
            }
            var start = 0;
            for (var i = 0; i < span.Text.Length; i++)
            {
                var c = span.Text[i];
                var at = offset + i;
                var next = at + 1 < text.Length ? text.Text[at + 1] : '\0';
                // Kana punctuation has been identified upstream; in ASCII, only recognize
                // a terminal mark (or one followed by whitespace), not punctuation in tokens.
                var typedMark = span.Kind == SpanKind.Punctuation && c is '、' or '。';
                var asciiMark = span.Kind == SpanKind.English && c is ',' or '.' &&
                    (next == '\0' || char.IsWhiteSpace(next)) &&
                    at > 0 && char.IsAsciiLetter(text.Text[at-1]);
                if (typedMark || asciiMark)
                {
                    if (start < i) parts.Add(ComposedText.Of(span.Kind, span.Text[start..i]));
                    var comma = c is ',' or '、';
                    var english = hasLatin && !hasJapanese;
                    if (english)
                    {
                        var mark = comma ? "," : ".";
                        parts.Add(ComposedText.English(mark + (!addEnglishSpace || char.IsWhiteSpace(next) ? "" : " ")));
                    }
                    else parts.Add(ComposedText.Of(SpanKind.Japanese, comma ? "、" : "。"));
                    if (!comma) (hasJapanese, hasLatin) = (false, false);
                    start = i + 1;
                }
                else
                {
                    hasJapanese |= span.Kind == SpanKind.Japanese && NotationRules.HasJapanese(c.ToString());
                    hasLatin |= span.Kind == SpanKind.English && char.IsAsciiLetter(c);
                }
            }
            if (start < span.Text.Length) parts.Add(ComposedText.Of(span.Kind, span.Text[start..]));
            offset += span.Text.Length;
        }
        return ComposedText.Concat(parts);
    }
}
