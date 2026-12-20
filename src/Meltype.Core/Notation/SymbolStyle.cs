// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

using System.Collections.Frozen;
using Meltype.Config;

namespace Meltype.Notation;

/// <summary>
/// 設定「記号の形」(<see cref="Settings.Symbols"/>) を、打った記号 1 文字ごとの形にしたもの。形の無い記号は Meltype が決める。
/// 同じ設定から作ったものは等しい (入力の途中で読み直すかを比べる)。
/// </summary>
internal sealed class SymbolStyle : IEquatable<SymbolStyle>
{
    public static readonly SymbolStyle Auto = new(FrozenDictionary<char, char>.Empty, "");

    private readonly FrozenDictionary<char, char> _fixed;

    /// <summary>形を決めた記号と形を並べた文字列 (区間分けの控えのキーにも使う)。</summary>
    public string Key { get; }

    internal bool OriginalWidths { get; }
    private FrozenDictionary<char, char> LatinWidths { get; init; } = FrozenDictionary<char, char>.Empty;
    internal char ContextualWidth(char c, bool latin) =>
        (latin ? LatinWidths.GetValueOrDefault(c, c) : Fixed(c) ?? FullWidth(c));
    internal static char FullWidth(char ascii) => (char)(ascii + 0xFEE0);

    private SymbolStyle(FrozenDictionary<char, char> fixedForms, string key, bool originalWidths = false)
    {
        _fixed = fixedForms;
        Key = key;
        OriginalWidths = originalWidths;
    }

    /// <summary>設定の値から作る。値は <see cref="Settings.Normalize"/> が <see cref="SymbolRow.IsValid"/> のものだけにしている。</summary>
    internal static bool WidthSymbol(char c) => SymbolForms.Is(c) && c is not ('!' or '?' or '~');

    public static SymbolStyle Of(IReadOnlyDictionary<string, string> symbols,
        bool originalIme = false, Func<char, bool, char?>? learned = null)
    {
        if (symbols.Count == 0 && !originalIme) return Auto;
        var forms = new Dictionary<char, char>();
        foreach (var (typed, form) in symbols.OrderBy(p => p.Key, StringComparer.Ordinal))
        {
            if (!SymbolRow.IsValid(typed, form)) throw new ArgumentException($"記号の形の設定 {typed} → {form} は選べる形でない", nameof(symbols));
            for (var i = 0; i < typed.Length; i++) forms[typed[i]] = form[i];
        }
        Dictionary<char, char> latin = [];
        if (originalIme)
            for (var c = '!'; c <= '~'; c++)
                if (WidthSymbol(c))
                {
                    latin[c] = learned?.Invoke(c, true) ?? c;
                    forms[c] = learned?.Invoke(c, false) ?? forms.GetValueOrDefault(c, FullWidth(c));
                }
        var key = (originalIme ? "seIME:" + string.Concat(latin.Select(p => $"{p.Key}{p.Value}")) + ":" : "") +
            string.Concat(forms.Select(p => $"{p.Key}{p.Value}"));
        return new(forms.ToFrozenDictionary(), key, originalIme) { LatinWidths = latin.ToFrozenDictionary() };
    }

    /// <summary>打った記号 c に決めた形。Meltype が決める記号なら null。</summary>
    public char? Fixed(char c) => _fixed.TryGetValue(c, out var form) ? form : null;

    public bool Equals(SymbolStyle? other) => other is not null && Key == other.Key;

    public override bool Equals(object? obj) => Equals(obj as SymbolStyle);

    public override int GetHashCode() => Key.GetHashCode(StringComparison.Ordinal);
}
