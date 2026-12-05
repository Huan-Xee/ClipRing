namespace PasteBack.Wpf;

internal enum GestureAction { None, Arm, Paste, Advance, Search, Commit, Cancel }
internal enum Phase { Idle, Waiting, Choosing, UntilRelease }

internal sealed class Gesture
{
    internal Phase State { get; private set; }
    private bool ordinaryV;
    private bool controlHeld;
    private int interceptedKey;

    internal Gesture(bool vAlreadyDown = false) => ordinaryV = vAlreadyDown;

    internal void Open()
    {
        if (State == Phase.Waiting) State = Phase.Choosing;
    }

    internal void Cancel()
    {
        if (State != Phase.Idle) State = Phase.UntilRelease;
    }

    internal (GestureAction Action, bool Consume) Key(int key, bool down, bool control, bool modified, bool eligible)
    {
        bool controlEdge = control && !controlHeld;
        controlHeld = control;
        if (interceptedKey != 0 && key == interceptedKey)
        {
            if (!down) interceptedKey = 0;
            return (GestureAction.None, true);
        }
        if (key == 'V')
        {
            if (State != Phase.Idle)
            {
                if (down) return (GestureAction.None, true);
                var action = State switch {
                    Phase.Waiting => GestureAction.Paste,
                    Phase.Choosing => GestureAction.Commit,
                    _ => GestureAction.None
                };
                State = Phase.Idle;
                return (action, true);
            }
            if (down && !ordinaryV && eligible && control && !modified)
            {
                State = Phase.Waiting;
                return (GestureAction.Arm, true);
            }
            ordinaryV = down;
        }
        else if (key is 0x11 or 0xA2 or 0xA3)
        {
            if (State == Phase.Waiting && !control)
            {
                Cancel();
                return (GestureAction.Paste, false);
            }
            if (State == Phase.Choosing && controlEdge && !modified) return (GestureAction.Advance, false);
        }
        else if (down && State is Phase.Choosing or Phase.Waiting)
        {
            bool pending = State == Phase.Waiting;
            Cancel();
            if (!pending && key == 'F' && !modified)
            {
                interceptedKey = key;
                return (GestureAction.Search, true);
            }
            if (!pending && key == 0x1B) interceptedKey = key;
            return (pending ? GestureAction.Paste : GestureAction.Cancel, interceptedKey == key);
        }
        return (GestureAction.None, false);
    }
}
