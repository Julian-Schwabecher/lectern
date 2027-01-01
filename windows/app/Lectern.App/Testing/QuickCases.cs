// What is made late or kept, so that the window stays quick, still says what it would say if all of it were made anew.
using System.Reflection;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Shapes;
using Lectern.App.Fakes;
using Lectern.App.Main;
using Lectern.App.Pages;
using Lectern.Core;

namespace Lectern.App;

public static partial class UiTest
{
    private static IEnumerable<UiCase> QuickCases =>
    [
        new("quick-sidebar", async s =>
        {
            var pane = s.All<NavigationPane>().Single();
            ListBoxItem Of(string cls) => Tree(pane).OfType<ListBoxItem>().First(i => i.Tag is ValueTuple<PageKey, string?> t && t == (PageKey.Lectures, cls));
            var calculus = Of("Calculus");
            s.Check(calculus.ContextMenu is { Items.Count: 0 }, "the menu is not made before somebody asks");
            var late = Ask(calculus);
            // One that is there from the start: to the keyboard there is no difference.
            var physics = Of("Physics");
            physics.ContextMenu = ClassMenu.Of(s.Window, "Physics");
            var early = Ask(physics);
            s.Check(late == early && late.Contains("open"), $"it opens as one that was made before: {late}, {early}");
            var menu = calculus.ContextMenu!.Items.OfType<MenuItem>().ToList();
            s.Check(menu.Select(m => (string)m.Header).SequenceEqual(["Record class", "Word list…", "Hand over lectures…", "Colour", "Icon"]), "it has everything: " + string.Join(", ", menu.Select(m => m.Header)));
            s.Check(menu[3].Items.Count == Parts.ClassColours.Palette.Length && menu[4].Items.Count > 30, "with the colours and the icons");
            Ask(calculus);
            s.Check(calculus.ContextMenu.Items.OfType<MenuItem>().Count() == 5, "once");

            s.Fakes.Engine.LiveDraft = "some words";
            await Stage.Settle();
            s.Check(ReferenceEquals(Of("Calculus"), calculus), "nothing new: the rows stay");
            s.Fakes.Engine.Jobs = [new("A lecture", JobStage.Failed, null, "No words")];
            await Stage.Settle();
            s.Check(s.Small || Tree(pane).OfType<TextBlock>().Any(t => t.Text == "1 failed"), "a failed job is said");
            var one = s.Fakes.Library.Lectures.First(l => l.Class == "Calculus");
            var before = s.Fakes.Library.Lectures.Count(l => l.Class == "Calculus");
            s.Fakes.Library.Move(one, "Physics");
            await Stage.Settle();
            s.Check(System.Windows.Automation.AutomationProperties.GetName(Of("Calculus")) == $"Calculus, {before - 1} lectures", "a lecture that moved is counted there");

            // The menu key and Shift+F10, through WPF's own code for them.
            // This window is never in front, so Windows may close the menu again at once: what it did meanwhile counts.
            static string Ask(ListBoxItem item)
            {
                var (menu, did) = (item.ContextMenu!, new List<string>());
                var open = System.ComponentModel.DependencyPropertyDescriptor.FromProperty(ContextMenu.IsOpenProperty, typeof(ContextMenu));
                EventHandler changed = (_, _) => did.Add($"{(menu.IsOpen ? "open" : "closed")} with {menu.Items.Count}");
                open.AddValueChanged(menu, changed);
                var service = typeof(FrameworkElement).GetProperty("PopupControlService", BindingFlags.NonPublic | BindingFlags.Static)!.GetValue(null)!;
                var key = new KeyEventArgs(Keyboard.PrimaryDevice, PresentationSource.FromVisual(item)!, 0, Key.Apps) { RoutedEvent = UIElement.KeyUpEvent, Source = item };
                service.GetType().GetMethod("RaiseContextMenuOpeningEvent", BindingFlags.NonPublic | BindingFlags.Instance, [typeof(KeyEventArgs)])!.Invoke(service, [key]);
                menu.IsOpen = false;
                open.RemoveValueChanged(menu, changed);
                return string.Join(", ", did);
            }
        }),
        new("quick-words", async s =>
        {
            var random = new Random(3);
            string[] sources = ["# from: hand-edited word list", "# from: syllabus", "# from: Canvas documents"];
            var text = string.Concat(sources.Select((from, n) => from + "\n" + string.Concat(Enumerable.Range(0, 40).Select(i => i % 2 == 0 ? $"w{n}x{i}: h{i}, g{i}\n" : $"w{n}x{i}\n"))));
            var list = new WordListText(text);
            var view = new WordListView(list, () => { });
            var page = new ScrollViewer { Content = view };
            s.Window.ShowSheet("Words", page);
            await Stage.Settle();
            Same("all of a long list is there in the end");
            for (var turn = 0; turn < 40; turn++)
            {
                var at = random.Next(list.Words.Count);
                var word = list.Words[at].Word;
                switch (turn % 4)
                {
                    case 0: Press("Remove " + word); break;
                    case 1:
                        Press("Edit " + word);
                        Box($"Right word of {word}").Text = "changed" + turn;
                        Press("Done");
                        break;
                    case 2:
                        Press("Edit " + word);
                        Press("Cancel");
                        break;
                    default:
                        Box("Right word").Text = "new" + turn;
                        Press("Add word");
                        break;
                }
                Same($"step {turn}, {word}");
            }
            // To the last one, so that groups go and the headings with them.
            while (list.Words.Count > 0)
            {
                Press("Remove " + list.Words[random.Next(list.Words.Count)].Word);
                if (list.Words.Count % 7 == 0 || list.Words.Count < 4) Same($"{list.Words.Count} left");
            }
            await Stage.Settle();

            void Press(string name) => WordListView.Buttons(view).First(b => Stage.NameOf(b) == name).RaiseEvent(new(System.Windows.Controls.Primitives.ButtonBase.ClickEvent));
            TextBox Box(string name) => Logical(view).OfType<TextBox>().First(b => Stage.NameOf(b) == name);
            void Same(string what)
            {
                var fresh = new WordListView(new(list.ToString()), () => { });
                typeof(WordListView).GetMethod("Whole", BindingFlags.NonPublic | BindingFlags.Instance)!.Invoke(fresh, null);
                var (now, then) = (Shown(view), Shown(fresh));
                s.Check(now == then, $"{what}: the rows are those of a new view\n{now}\n--\n{then}");
            }
            static string Shown(WordListView view) => string.Join("|", Logical(view).OfType<FrameworkElement>()
                .Where(e => e is TextBlock { Text.Length: > 0 } or Rectangle or System.Windows.Controls.Button or TextBox)
                .Select(e => $"{(e is TextBlock t ? t.Text : e.GetType().Name + Stage.NameOf(e))} {e.Visibility} {e.Margin}"));
            static IEnumerable<DependencyObject> Logical(DependencyObject top) =>
                LogicalTreeHelper.GetChildren(top).OfType<DependencyObject>().SelectMany(c => Logical(c).Prepend(c));
        }),
    ];
}
