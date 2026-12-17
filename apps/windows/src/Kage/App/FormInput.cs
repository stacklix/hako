using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;

namespace Kage.Shell;

internal static class FormInput
{
    internal static void FocusRow(object sender, MouseButtonEventArgs e)
    {
        // Native editors and row buttons retain their own cursor and selection behavior.
        for (var source = e.OriginalSource as DependencyObject; source != null;
             source = source is Visual ? VisualTreeHelper.GetParent(source) : LogicalTreeHelper.GetParent(source))
        {
            if (source is TextBoxBase or ButtonBase or ComboBox) return;
            if (ReferenceEquals(source, sender)) break;
        }
        if (sender is FrameworkElement { Tag: TextBox input } && input.IsEnabled && !input.IsReadOnly)
            input.Focus();
    }
}
