using System;
using System.Collections.Generic;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;

namespace PasteBack.Wpf;

public static class SearchPreview
{
    private const int MaxPreviewLength = 160;

    public static readonly DependencyProperty SourceTextProperty = DependencyProperty.RegisterAttached(
        "SourceText", typeof(string), typeof(SearchPreview), new PropertyMetadata(null, Update));
    public static readonly DependencyProperty TermsProperty = DependencyProperty.RegisterAttached(
        "Terms", typeof(string[]), typeof(SearchPreview), new FrameworkPropertyMetadata(
            Array.Empty<string>(), FrameworkPropertyMetadataOptions.Inherits, Update));

    public static string? GetSourceText(DependencyObject target) => (string?)target.GetValue(SourceTextProperty);
    public static void SetSourceText(DependencyObject target, string? value) => target.SetValue(SourceTextProperty, value);
    public static string[] GetTerms(DependencyObject target) => (string[])target.GetValue(TermsProperty);
    public static void SetTerms(DependencyObject target, string[] terms) => target.SetValue(TermsProperty, terms);

    private static void Update(DependencyObject target, DependencyPropertyChangedEventArgs change)
    {
        if (target is not TextBlock block) return;
        var source = GetSourceText(block);
        if (source == null)
        {
            if (change.Property == SourceTextProperty) block.Inlines.Clear();
            return;
        }

        var terms = GetTerms(block);
        var anchors = new List<(int Start, int End)>();
        foreach (string term in terms)
        {
            if (term.Length == 0) continue;
            int hit = source.IndexOf(term, StringComparison.OrdinalIgnoreCase);
            if (hit >= 0) anchors.Add((hit, hit + term.Length));
        }
        if (anchors.Count == 0)
        {
            int end = SafeEnd(source, Math.Min(source.Length, MaxPreviewLength));
            block.Inlines.Clear();
            block.Inlines.Add(new Run(SingleLine(source[..end]) + (end < source.Length ? "…" : "")));
            return;
        }

        // Keep nearby hits together. For distant terms, show a little context from each
        // match instead of letting a long gap push the next keyword outside the panel.
        anchors.Sort();
        int context = anchors.Count == 1 ? 5 : 2;
        var windows = new List<(int Start, int End)>();
        foreach (var hit in anchors)
        {
            int start = Math.Max(0, hit.Start - context);
            int end = Math.Min(source.Length, hit.End + context);
            if (windows.Count > 0 && start <= windows[^1].End + 2)
                windows[^1] = (windows[^1].Start, Math.Max(windows[^1].End, end));
            else
                windows.Add((start, end));
        }
        windows[^1] = (windows[^1].Start, Math.Min(source.Length, windows[^1].End + 48));

        block.Inlines.Clear();
        int budget = MaxPreviewLength;
        int lastEnd = 0;
        foreach (var window in windows)
        {
            if (budget <= 0) break;
            int start = window.Start;
            if (start > 0 && char.IsLowSurrogate(source[start])) start--;
            int end = SafeEnd(source, Math.Min(window.End, start + budget));
            if (start > lastEnd) block.Inlines.Add(new Run("…"));
            AppendHighlighted(block, source[start..end], terms, anchors, start);
            budget -= end - start;
            lastEnd = end;
        }
        if (lastEnd < source.Length) block.Inlines.Add(new Run("…"));
    }

    private static void AppendHighlighted(TextBlock block, string snippet, string[] terms,
        List<(int Start, int End)> anchors, int offset)
    {
        var matches = new bool[snippet.Length];
        // Also mark a match clipped by the preview length limit.
        foreach (var hit in anchors)
        {
            int from = Math.Max(0, hit.Start - offset);
            int to = Math.Min(snippet.Length, hit.End - offset);
            if (from < to) matches.AsSpan(from, to - from).Fill(true);
        }
        foreach (string term in terms)
        {
            if (term.Length == 0) continue;
            int pos = 0;
            while ((pos = snippet.IndexOf(term, pos, StringComparison.OrdinalIgnoreCase)) >= 0)
            {
                matches.AsSpan(pos, term.Length).Fill(true);
                pos++;
            }
        }
        for (int start = 0; start < snippet.Length;)
        {
            int end = start + 1;
            while (end < snippet.Length && matches[end] == matches[start]) end++;
            var run = new Run(SingleLine(snippet[start..end]));
            if (matches[start]) run.FontWeight = FontWeights.Bold;
            block.Inlines.Add(run);
            start = end;
        }
    }

    private static int SafeEnd(string text, int end) =>
        end > 0 && end < text.Length && char.IsHighSurrogate(text[end - 1]) && char.IsLowSurrogate(text[end])
            ? end + 1 : end;

    private static string SingleLine(string text) => text.Replace('\r', ' ').Replace('\n', ' ').Replace('\t', ' ');
}
