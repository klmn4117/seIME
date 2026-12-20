// SPDX-License-Identifier: GPL-3.0-or-later
using Meltype.Notation;

namespace Meltype.Composition;

/// <summary>A personal width preference per symbol and script class, without storing text.</summary>
internal static class OriginalImeSymbolWidth
{
    private static string SymbolContext(bool latin) => latin ? "latin symbol width" : "japanese symbol width";

    internal static SymbolStyle Style(CompositionEnv env, bool useLearning)
    {
        var store = useLearning ? env.Services.OriginalImeSymbolWidths : null;
        return SymbolStyle.Of(env.Settings.Symbols, env.Settings.OriginalImeTechnicalText,
            store is not { Count: > 0, Enabled: true } ? null : (c, latin) =>
            {
                var half = c.ToString();
                var full = CompositionText.ToFullWidth(half);
                return store.Prefer(half, half, [half, full], "", SymbolContext(latin)) is not null ? full[0] :
                    store.Prefer(half, full, [half, full], "", SymbolContext(latin)) is not null ? c : null;
            });
    }

    internal static Clause Clause(CompositionInput input, char symbol)
    {
        var half = symbol.ToString();
        var full = CompositionText.ToFullWidth(half);
        var shown = (input.Text.Options.Symbols.Fixed(symbol) ?? symbol).ToString();
        return new Clause.Japanese(half, ClauseCandidates.Distinct(shown, half, full,
            SymbolForms.Japanese(symbol, SymbolStyle.Auto).ToString())) { Raw = half };
    }

    internal static void Record(CompositionInput input, CompositionEnv env, IReadOnlyList<ChosenClause> clauses, int? through = null)
    {
        if (!env.Settings.OriginalImeTechnicalText || CompositionLifecycle.IsPrivate(input, env) ||
            input.Reconversion is not null || input.Learning.EscReverted ||
            env.Services.OriginalImeSymbolWidths is not { Enabled: true } store) return;
        var surface = string.Concat(clauses.Select(c => c.Text));
        var offset = 0;
        for (var index = 0; index < (through ?? clauses.Count); index++)
        {
            var choice = clauses[index];
            var at = offset;
            offset += choice.Text.Length;
            if (!choice.Changed || choice.Reading is not [var c] || !SymbolStyle.WidthSymbol(c)) continue;
            var latin = OriginalImeWidthContext.LatinBeside(surface, at);
            var half = c.ToString();
            var full = CompositionText.ToFullWidth(half);
            if (choice.Text == full) store.Teach(half, half, full, "", SymbolContext(latin));
            else if (choice.Text == half) store.Teach(half, full, half, "", SymbolContext(latin));
        }
    }
}