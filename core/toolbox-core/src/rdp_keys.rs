//! The Mac's Command key in a remote desktop session.
//!
//! Command is the remote desktop's Windows key, with two exceptions the app
//! decides on: a shortcut the Mac keeps for itself (⌘W closes the pane), and
//! one the remote is to get with Control in place of Command (⌘V is Ctrl+V
//! there). So the Windows key cannot go down the moment Command does. Windows
//! opens its Start menu when the key comes up with nothing pressed in
//! between, and takes Windows+V for something else than a paste. The key is
//! held back until it is known what Command was pressed for.

/// A key going down or up on the remote desktop, as a PC/AT set 1 scancode.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct KeyEvent {
    pub(crate) code: u8,
    pub(crate) extended: bool,
    pub(crate) pressed: bool,
}

impl KeyEvent {
    const fn new(code: u8, extended: bool, pressed: bool) -> Self {
        Self { code, extended, pressed }
    }
}

/// The left and right Windows keys.
const WINDOWS: [(u8, bool); 2] = [(0x5B, true), (0x5C, true)];
/// The left Control key.
const CONTROL: (u8, bool) = (0x1D, false);

/// What the Mac's two Command keys have come to on the remote desktop.
#[derive(Debug, Default)]
pub(crate) struct CommandKeys {
    /// Held on the Mac: left, right.
    held: [bool; 2],
    /// Down on the remote, as its Windows keys.
    down: [bool; 2],
    /// Command was pressed for something that is not the remote's to see as
    /// its Windows key, so letting go of it is not a tap of that key.
    used: bool,
}

impl CommandKeys {
    /// A Command key went down or up on the Mac. Going down sends nothing
    /// yet. Coming up lets go of the Windows key if it went down meanwhile,
    /// and is a tap of it (the Start menu) if Command was pressed and let
    /// go with nothing else.
    pub(crate) fn changed(&mut self, right: bool, pressed: bool) -> Vec<KeyEvent> {
        let side = usize::from(right);
        let (code, extended) = WINDOWS[side];
        let mut events = Vec::new();
        if pressed {
            if self.held == [false, false] {
                self.used = false;
            }
            self.held[side] = true;
            return events;
        }
        if self.down[side] {
            events.push(KeyEvent::new(code, extended, false));
        } else if self.held[side] && !self.used {
            events.push(KeyEvent::new(code, extended, true));
            events.push(KeyEvent::new(code, extended, false));
        }
        self.held[side] = false;
        self.down[side] = false;
        events
    }

    /// Another key or a mouse button is about to go down: Command held with
    /// it is the Windows key, which goes down first.
    pub(crate) fn before_press(&mut self) -> Vec<KeyEvent> {
        let mut events = Vec::new();
        for (side, (code, extended)) in WINDOWS.into_iter().enumerate() {
            if self.held[side] && !self.down[side] {
                self.down[side] = true;
                events.push(KeyEvent::new(code, extended, true));
            }
        }
        events
    }

    /// Command with this key is to reach the remote as Control with it: the
    /// whole stroke, with the Windows key out of the way.
    pub(crate) fn with_control(&mut self, code: u8, extended: bool) -> Vec<KeyEvent> {
        let mut events = Vec::new();
        // A Windows key that went down for an earlier shortcut comes up
        // first. That is not a tap: a key was pressed while it was down.
        for (side, (code, extended)) in WINDOWS.into_iter().enumerate() {
            if std::mem::take(&mut self.down[side]) {
                events.push(KeyEvent::new(code, extended, false));
            }
        }
        self.used = true;
        events.extend([
            KeyEvent::new(CONTROL.0, CONTROL.1, true),
            KeyEvent::new(code, extended, true),
            KeyEvent::new(code, extended, false),
            KeyEvent::new(CONTROL.0, CONTROL.1, false),
        ]);
        events
    }

    /// The Mac kept the shortcut Command was pressed for.
    pub(crate) fn kept_by_the_mac(&mut self) {
        self.used = true;
    }

    /// The keyboard went elsewhere: nothing is held any more. The session
    /// lets go of every key on the remote itself.
    pub(crate) fn reset(&mut self) {
        *self = Self::default();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const V: u8 = 0x2F;

    fn down(code: u8, extended: bool) -> KeyEvent {
        KeyEvent::new(code, extended, true)
    }

    fn up(code: u8, extended: bool) -> KeyEvent {
        KeyEvent::new(code, extended, false)
    }

    #[test]
    fn command_alone_is_a_tap_of_the_windows_key() {
        let mut keys = CommandKeys::default();
        assert_eq!(keys.changed(false, true), [], "nothing until it is known what Command is for");
        assert_eq!(keys.changed(false, false), [down(0x5B, true), up(0x5B, true)]);
        // The right one is the right Windows key.
        assert_eq!(keys.changed(true, true), []);
        assert_eq!(keys.changed(true, false), [down(0x5C, true), up(0x5C, true)]);
    }

    #[test]
    fn command_with_another_key_is_the_windows_key_held() {
        let mut keys = CommandKeys::default();
        keys.changed(false, true);
        assert_eq!(keys.before_press(), [down(0x5B, true)]);
        assert_eq!(keys.before_press(), [], "it goes down once");
        assert_eq!(keys.changed(false, false), [up(0x5B, true)], "let go, not tapped again");
    }

    #[test]
    fn a_control_shortcut_never_shows_the_windows_key() {
        let mut keys = CommandKeys::default();
        keys.changed(false, true);
        assert_eq!(keys.with_control(V, false), [down(0x1D, false), down(V, false), up(V, false), up(0x1D, false)]);
        assert_eq!(keys.changed(false, false), [], "no tap: Command was used");
        // The next press of Command starts afresh.
        keys.changed(false, true);
        assert_eq!(keys.changed(false, false), [down(0x5B, true), up(0x5B, true)]);
    }

    #[test]
    fn a_control_shortcut_after_a_windows_shortcut_lets_go_of_the_windows_key_first() {
        let mut keys = CommandKeys::default();
        keys.changed(false, true);
        assert_eq!(keys.before_press(), [down(0x5B, true)]); // ⌘R, say
        assert_eq!(
            keys.with_control(V, false),
            [up(0x5B, true), down(0x1D, false), down(V, false), up(V, false), up(0x1D, false)]
        );
        // Still holding Command, then another key of the remote's own.
        assert_eq!(keys.before_press(), [down(0x5B, true)]);
        assert_eq!(keys.changed(false, false), [up(0x5B, true)]);
    }

    #[test]
    fn a_shortcut_the_mac_kept_is_not_a_tap() {
        let mut keys = CommandKeys::default();
        keys.changed(false, true);
        keys.kept_by_the_mac();
        assert_eq!(keys.changed(false, false), []);
    }

    #[test]
    fn a_release_without_a_press_is_nothing() {
        // Command went down while the keyboard was elsewhere.
        let mut keys = CommandKeys::default();
        assert_eq!(keys.changed(false, false), []);
        assert_eq!(keys.before_press(), []);
    }

    #[test]
    fn losing_the_keyboard_forgets_what_was_held() {
        let mut keys = CommandKeys::default();
        keys.changed(false, true);
        keys.before_press();
        keys.reset();
        assert_eq!(keys.before_press(), [], "Command is no longer held");
        assert_eq!(keys.changed(false, false), [], "and its release, seen late, is nothing");
    }

    #[test]
    fn both_command_keys_are_told_apart() {
        let mut keys = CommandKeys::default();
        keys.changed(false, true);
        keys.changed(true, true);
        assert_eq!(keys.before_press(), [down(0x5B, true), down(0x5C, true)]);
        assert_eq!(keys.changed(true, false), [up(0x5C, true)]);
        assert_eq!(keys.changed(false, false), [up(0x5B, true)]);
    }
}
