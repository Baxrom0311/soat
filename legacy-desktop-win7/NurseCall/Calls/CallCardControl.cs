using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Media;
using NurseCall.Core;
using NurseCall.Theme;

namespace NurseCall.Calls
{
    /// <summary>
    /// One waiting patient -- built in code rather than XAML (this whole
    /// project cannot be compiled on the machine that wrote it; minimizing
    /// XAML keeps mistakes catchable by the C# compiler on every commit
    /// instead of only surfacing on the next windows-latest CI run).
    /// Visual structure ported from mobile-flutter/lib/calls/call_card.dart:
    /// a big room number, a floor chip, an elapsed-time chip, and an
    /// acknowledge button, tinted by the waiting step's colour.
    /// </summary>
    public class CallCardControl : Border
    {
        private readonly TextBlock _elapsedText;
        private readonly Button _ackButton;
        private readonly TextBlock _ackLabel;
        private readonly Border _floorChip;
        private readonly TextBlock _floorText;
        private bool _busy;
        private int _step;

        public Call Call { get; }
        public event Action? Acknowledge;

        public CallCardControl(Call call, DateTime now)
        {
            Call = call;
            CornerRadius = new CornerRadius(16);
            Margin = new Thickness(0, 0, 0, 14);
            Padding = new Thickness(16);
            BorderThickness = new Thickness(1);
            Effect = UiHelpers.Elevation();

            var root = new StackPanel();

            var topRow = new Grid();
            topRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            topRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            topRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var roomAndFloor = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Bottom };
            roomAndFloor.Children.Add(new TextBlock
            {
                Text = call.RoomNumber.Trim(),
                FontSize = RoomFontSize(call.RoomNumber),
                FontWeight = FontWeights.Bold,
                Foreground = Brushes.White,
                VerticalAlignment = VerticalAlignment.Bottom,
                TextTrimming = TextTrimming.CharacterEllipsis,
            });
            _floorText = new TextBlock
            {
                Text = $"{call.Floor}-qavat",
                FontSize = 12,
                FontWeight = FontWeights.Bold,
            };
            _floorChip = new Border
            {
                Margin = new Thickness(10, 0, 0, 6),
                Padding = new Thickness(10, 2, 10, 2),
                CornerRadius = new CornerRadius(6),
                BorderThickness = new Thickness(1),
                Child = _floorText,
            };
            roomAndFloor.Children.Add(_floorChip);
            Grid.SetColumn(roomAndFloor, 0);
            topRow.Children.Add(roomAndFloor);

            _elapsedText = new TextBlock
            {
                Text = AgeStep.ElapsedLabel(call.Waited(now)),
                FontSize = 17,
                FontWeight = FontWeights.Bold,
                VerticalAlignment = VerticalAlignment.Center,
                HorizontalAlignment = HorizontalAlignment.Right,
            };
            Grid.SetColumn(_elapsedText, 2);
            topRow.Children.Add(_elapsedText);

            root.Children.Add(topRow);

            _ackLabel = new TextBlock
            {
                Text = "Qabul qilish",
                FontWeight = FontWeights.Bold,
                HorizontalAlignment = HorizontalAlignment.Center,
            };
            _ackButton = new Button
            {
                Content = _ackLabel,
                Margin = new Thickness(0, 16, 0, 0),
                Height = 46,
                BorderThickness = new Thickness(0),
                Cursor = System.Windows.Input.Cursors.Hand,
                Template = AckButtonTemplate(),
            };
            _ackButton.Click += (s, e) => Acknowledge?.Invoke();
            root.Children.Add(_ackButton);

            Child = root;
            ApplyStep(AgeStep.Compute(call.Waited(now)));
        }

        /// <summary>
        /// A room number is not always "101": the clinics running this today
        /// have rooms called "306- xona" and "314-xona " (nine characters,
        /// spaces included), and the server puts no limit on the field. At 48
        /// point a card narrowed to its 300px minimum has roughly 135px for
        /// the number, so a nine-character one would push the elapsed-time
        /// clock out of the row and then be clipped mid-character by the
        /// Grid. The size therefore follows the length, same ladder as the
        /// watch app, with trimming as the last resort.
        /// </summary>
        private static double RoomFontSize(string roomNumber)
        {
            var length = (roomNumber ?? string.Empty).Trim().Length;
            if (length <= 4) return 48;
            if (length <= 6) return 34;
            if (length <= 9) return 26;
            return 20;
        }

        /// <summary>
        /// Paints everything the waiting step colours: the card, the floor
        /// chip, the clock and the acknowledge button. Called again from
        /// <see cref="Tick"/> whenever the step changes -- the colours used
        /// to be set once in the constructor, so a call that arrived calm
        /// stayed calm-coloured however long it then waited.
        /// </summary>
        private void ApplyStep(int step)
        {
            _step = step;
            var style = WpfTokens.StepBrushes(step);
            Background = style.Card;
            BorderBrush = style.Border;
            _floorChip.Background = style.Card;
            _floorChip.BorderBrush = style.Border;
            _floorText.Foreground = style.Accent;
            _elapsedText.Foreground = style.Accent;
            _ackLabel.Foreground = style.ButtonInk;
            _ackButton.Background = style.ButtonGradient();
        }

        /// <summary>
        /// Built in code (FrameworkElementFactory, not XAML/a Style
        /// resource) because this is a plain C# class with no XAML of its
        /// own. Without this, the button falls back to the OS's default
        /// chrome, which paints its own face over most of our gradient --
        /// on the one button this whole app exists to make someone press.
        /// </summary>
        private static ControlTemplate AckButtonTemplate()
        {
            var border = new FrameworkElementFactory(typeof(Border), "Bg");
            border.SetBinding(Border.BackgroundProperty, new Binding("Background") { RelativeSource = RelativeSource.TemplatedParent });
            border.SetValue(Border.CornerRadiusProperty, new CornerRadius(12));

            var content = new FrameworkElementFactory(typeof(ContentPresenter));
            content.SetValue(FrameworkElement.HorizontalAlignmentProperty, HorizontalAlignment.Center);
            content.SetValue(FrameworkElement.VerticalAlignmentProperty, VerticalAlignment.Center);
            border.AppendChild(content);

            var template = new ControlTemplate(typeof(Button)) { VisualTree = border };
            template.Triggers.Add(new Trigger
            {
                Property = Button.IsMouseOverProperty, Value = true,
                Setters = { new Setter(UIElement.OpacityProperty, 0.88, "Bg") },
            });
            template.Triggers.Add(new Trigger
            {
                Property = Button.IsPressedProperty, Value = true,
                Setters = { new Setter(UIElement.OpacityProperty, 0.7, "Bg") },
            });
            template.Triggers.Add(new Trigger
            {
                Property = Button.IsEnabledProperty, Value = false,
                Setters = { new Setter(UIElement.OpacityProperty, 0.5, "Bg") },
            });
            return template;
        }

        /// <summary>
        /// Refreshes the running clock, and the colours when the wait has
        /// crossed into the next step -- called every second by the owning
        /// panel, not a full rebuild.
        /// </summary>
        public void Tick(DateTime now)
        {
            var waited = Call.Waited(now);
            _elapsedText.Text = AgeStep.ElapsedLabel(waited);
            var step = AgeStep.Compute(waited);
            if (step != _step) ApplyStep(step);
        }

        /// <summary>Two taps while one request is in flight would mean two nurses believing they answered.</summary>
        public void SetBusy(bool busy)
        {
            _busy = busy;
            _ackButton.IsEnabled = !busy;
            _ackLabel.Text = busy ? "Yuborilmoqda..." : "Qabul qilish";
            Opacity = busy ? 0.6 : 1.0;
        }
    }
}
