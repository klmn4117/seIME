// SPDX-License-Identifier: GPL-3.0-or-later

namespace Meltype.Notation;

internal static class OriginalImeWidthContext
{
    // Classify the displayed composition, never raw romaji or document text.
    // Inline spaces and runs of ordinary punctuation do not create a new phrase.
    internal static bool LatinBeside(string text, int at) =>
        LatinOnSide(text, at - 1, -1) || LatinOnSide(text, at + 1, 1);

    private static bool LatinOnSide(string text, int at, int step)
    {
        for (var n = 0; n < 16 && at >= 0 && at < text.Length; n++, at += step)
        {
            var c = text[at];
            if (c is ' ' or '　' || SymbolStyle.WidthSymbol(c) ||
                c is >= '！' and <= '～' && SymbolStyle.WidthSymbol((char)(c - 0xFEE0))) continue;
            return char.IsAsciiLetter(c);
        }
        return false;
    }
}