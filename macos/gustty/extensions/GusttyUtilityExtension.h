#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

// Experimental version 3. Only Objective-C/Foundation/AppKit types cross the
// boundary; a bundle does not import or link against Gustty's Swift module.
// Immutable resolved configuration colors. Palette indices 0...255 use ANSI /
// xterm ordering (red 1, green 2, yellow/amber 3, blue 4). Background is opaque;
// window transparency and temporary terminal escape-sequence overrides are not
// part of this snapshot. Retaining a snapshot does not make it update in place.
@protocol GusttyThemeV3 <NSObject>
@property(nonatomic, readonly, copy) NSColor *background;
@property(nonatomic, readonly, copy) NSColor *foreground;
@property(nonatomic, readonly, copy) NSArray<NSColor *> *palette;
@end

NS_SWIFT_UI_ACTOR
@protocol GusttyUtilityContextV3 <NSObject>
// Available during both makeView methods. Identifies the underlying terminal
// (PANE_UUID / GUSTTY_TERMINAL_ID), not the transient utility session.
// Stable while moving/focusing a pane and across that pane's window restoration.
@property(nonatomic, readonly, copy) NSUUID *paneID;
// The terminal's last known working directory when this view is created, or
// nil if unknown. Restoration may use the saved shell launch directory before
// the shell reports one. This snapshot never follows later directory changes;
// persist an extension-owned project path in restoration state when needed.
@property(nonatomic, readonly, copy, nullable) NSString *initialWorkingDirectory;
// Available during both makeView methods. Re-read after themeDidChange.
@property(nonatomic, readonly) id<GusttyThemeV3> theme;
- (void)focusContent;
- (void)contentFocusChanged:(BOOL)focused;
@optional
// Live keyboard focus in the active app's key window, including text editors.
// False before mounting or after closing this view. Optional on older hosts.
@property(nonatomic, readonly) BOOL isFocused;
// Plain text: a nonblank title up to 120 characters and a message up to 1000.
// No Unicode Cc controls except LF/CR line endings and tabs in the message.
// Emoji joiners and text formatting marks are allowed. Available after
// makeView returns and the view is mounted. Notifications are allowed while
// focused; check isFocused if your extension prefers to stay quiet then.
// Replaces this view's previous notification. YES means accepted, not guaranteed
// delivery: host preferences and macOS notification permission still apply.
// Clicking returns to this exact view; closing it clears the notification.
- (BOOL)notifyWithTitle:(NSString *)title message:(NSString *)message NS_SWIFT_NAME(notify(title:message:));
- (void)dismissNotification;
// Call after per-view restoration state changes.
- (void)restorationStateDidChange;
// Request dismissal and reveal/focus the terminal, preserving the shell. The
// host asks before discarding unsaved changes. Save first to avoid that prompt.
// Repeated requests while prompting and calls from closed views do nothing.
- (void)backToTerminal;
@end

NS_SWIFT_UI_ACTOR
@protocol GusttyUtilityExtensionV3 <NSObject>
+ (id<GusttyUtilityExtensionV3>)createExtension;
@property(nonatomic, readonly) NSInteger apiVersion;
@property(nonatomic, readonly, copy) NSString *identifier;
@property(nonatomic, readonly, copy) NSString *title;
@property(nonatomic, readonly, copy) NSString *symbol;
- (NSView *)makeViewWithContext:(id<GusttyUtilityContextV3>)context NS_SWIFT_NAME(makeView(context:));
// The extension defines its JSON command schema. Both request and result must
// be UTF-8 JSON objects (request <= 2 KiB, result <= 256 KiB). These bounds
// leave room for JSON escaping inside Gustty's control frames. Calls run on
// the main actor; asynchronous/network work must not block it. The view is the
// exact target pane's makeView result, including restored and unfocused panes.
- (NSData *)handleCommand:(NSData *)request inView:(NSView *)view NS_SWIFT_NAME(handleCommand(_:in:));
@optional
// Called when a user requests Back to Terminal, closes a pane/tab/window, or
// quits. Return YES to require host confirmation before discarding changes.
// This is a synchronous query, not a place to save or show another dialog.
- (BOOL)hasUnsavedChangesInView:(NSView *)view NS_SWIFT_NAME(hasUnsavedChanges(in:));
// Called once when this view's session ends, including terminal/CLI exit and
// normal app termination. Cancel per-view tasks, timers and observers here.
// Cancellation of a close and moving/detaching a pane do not call this method.
// Forced teardown cannot be vetoed; crashes/force-quit cannot guarantee delivery.
// Do not erase restorable state: AppKit may still request a final snapshot.
- (void)viewWillClose:(NSView *)view NS_SWIFT_NAME(viewWillClose(_:));
// Opt in to live theme updates. The context already holds this new snapshot.
// Called on the main actor for the exact created view, even when unfocused.
// Update the existing view without discarding drafts, selection or focus.
- (void)themeDidChange:(id<GusttyThemeV3>)theme inView:(NSView *)view NS_SWIFT_NAME(themeDidChange(_:in:));
// Implement both to expose configurable actions. Return a fixed catalog of at
// most 128 dictionaries, each containing "id" and "title". IDs use 1-64 lowercase
// letters, digits, '_' or '-', starting with a letter; titles are 1-100 characters
// without controls. Duplicate IDs or invalid entries reject the catalog at load.
// No shortcuts are assigned automatically. Document the IDs for your users.
@property(nonatomic, readonly, copy) NSArray<NSDictionary<NSString *, NSString *> *> *actions;
// Called only for a declared ID, with the exact view created by makeView.
// The focused matching pane owns the shortcut, including when the action has
// nothing to do. Validate current state and show errors in your UI as needed.
// All calls run on the main actor and must return promptly without I/O.
- (void)performAction:(NSString *)action inView:(NSView *)view NS_SWIFT_NAME(performAction(_:in:));
// Implement both methods to opt into window restoration. The snapshot must be
// a UTF-8 JSON object <= 64 KiB. Include your own schema version; return nil to
// omit this pane. Store durable/shared data separately, never only here.
// All calls run on the main actor and must return promptly without I/O.
- (nullable NSData *)restorationStateForView:(NSView *)view NS_SWIFT_NAME(restorationState(for:));
// Validate the payload and handle old/unknown schemas (e.g. open a fresh view).
// Gustty has already checked the installed bundle's approval and identity.
- (NSView *)makeViewWithContext:(id<GusttyUtilityContextV3>)context
              restorationState:(NSData *)state NS_SWIFT_NAME(makeView(context:restorationState:));
@end

NS_ASSUME_NONNULL_END
