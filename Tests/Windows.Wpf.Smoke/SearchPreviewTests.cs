using System;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Interop;
using System.Windows.Media;
using PasteBack.Wpf;

internal static class SearchPreviewTests
{
    internal static void Run(HistoryWindow panel)
    {
        var target = new Window { Title = "Search preview test", Width = 120, Height = 64 };
        target.Show();
        var handle = Program.ActivateTestTarget(target);
        string source = "原文开头 " + new string('x', 500) + " 北京井径扩大，" + new string('y', 180) + " Pressure";
        var clip = new Clip(source);
        try
        {
            panel.Open([clip]);
            Check(panel.BeginSearch(handle), "search preview opens");
            panel.Query.Text = "井径 径扩大 pressure";
            panel.UpdateLayout();
            var row = panel.Rows.ItemContainerGenerator.ContainerFromIndex(0);
            var text = FindPreview(row, source) ?? throw new InvalidOperationException("Search preview missing from active row");
            var runs = text.Inlines.OfType<Run>().ToArray();
            var bold = runs.Where(r => r.FontWeight == FontWeights.Bold).Select(r => r.Text).ToArray();
            Check(bold.SequenceEqual(new[] { "井径扩大", "Pressure" }), "overlapping and distant terms are bold with original case");
            var rendered = string.Concat(runs.Select(r => r.Text));
            const string expected = "…北京井径扩大，y…y Pressure";
            if (!string.Equals(rendered, expected, StringComparison.Ordinal))
                throw new InvalidOperationException($"Unexpected visible runs: [{rendered}] (expected [{expected}])");
            Console.WriteLine("PASS long search result displays the context around the matches");
            Check(panel.Selection == clip && panel.Selection.Text == source, "selection retains the unabridged clipboard text");
            panel.Query.Clear();
            panel.UpdateLayout();
            var reset = FindPreview(panel.Rows.ItemContainerGenerator.ContainerFromIndex(0), source)!;
            var ordinary = reset.Inlines.OfType<Run>().Single();
            Check(ordinary.Text.StartsWith("原文开头", StringComparison.Ordinal) && ordinary.FontWeight != FontWeights.Bold,
                "empty query restores ordinary history preview");
        }
        finally
        {
            panel.Dismiss();
            target.Close();
        }
    }

    private static TextBlock? FindPreview(DependencyObject root, string source)
    {
        if (root is TextBlock block && SearchPreview.GetSourceText(block) == source) return block;
        for (int i = 0; i < VisualTreeHelper.GetChildrenCount(root); i++)
        {
            var match = FindPreview(VisualTreeHelper.GetChild(root, i), source);
            if (match != null) return match;
        }
        return null;
    }

    private static void Check(bool condition, string message)
    {
        if (!condition) throw new InvalidOperationException(message);
        Console.WriteLine("PASS " + message);
    }
}
