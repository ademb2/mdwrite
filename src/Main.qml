import QtQuick
import QtQuick.Controls
import QtQuick.Controls.Material
import QtQuick.Layouts
import QtQuick.Window
import Mdwrite 1.0
import "EditorMutations.js" as EditorMutations

ApplicationWindow {
    id: win
    width: 1280
    height: 820
    minimumWidth: 720
    minimumHeight: 520
    visible: true
    title: (backend.modified ? "* " : "") + backend.fileName + " - " + qsTr("Write")

    readonly property bool darkMode: backend.darkMode
    readonly property color pageColor: backend.themeBackground
    readonly property color textColor: backend.themeForeground
    readonly property color mutedColor: darkMode ? "#909191" : "#aeb1b5"
    readonly property color selectionFill: backend.themeSelection
    readonly property color selectionTextColor: backend.themeSelectionForeground
    // The theme's shade for panels, which the search bar, font picker and
    // tooltips sit on.
    readonly property color panelColor: backend.themePanelBackground
    // The desktop's text size knob (GNOME's text-scaling-factor, which
    // `omarchy display text size` drives) anchored so its 12px default leaves
    // the app at the sizes it was designed around, times the user's own
    // text size set with Ctrl+= / Ctrl+- / Ctrl+wheel.
    readonly property real textScale: backend.textScale
    readonly property int editorFontPixelSize: scaledSize(20)
    readonly property int footerHeight: scaledSize(32)
    // Never wider than the Flickable's viewport, whatever the floor asks for:
    // a tiling compositor can resize the window below its minimum width.
    readonly property int editorWidth: Math.min(
        Math.round(writerFontMetrics.averageCharacterWidth * 65),
        Math.max(360, width - Math.round(writerFontMetrics.averageCharacterWidth * 20)),
        Math.max(0, width - 48))
    property bool closeConfirmed: false
    // Edit shows the Markdown source; view shows it rendered (tables,
    // headings, images). Existing filled files open in view so they can be
    // read immediately; new windows and empty files open in edit.
    property bool editMode: true
    // The file whose onFileOpened has already run, so a reload of that file
    // can keep the mode and scroll position the writer chose while a newly
    // opened file starts as a rendered page at the top.
    property url openedFileUrl
    property bool searchOpen: false
    property bool searchUpdating: false
    property bool searchReplacing: false
    property var searchMatches: []
    property int searchMatchIndex: -1
    property url pendingOpenUrl
    property string pendingAction: ""
    property bool replaceOpen: false
    property bool awaitingPendingSave: false
    property int lastWindowVisibility: Window.Windowed

    // Chromium's wheel physics (cc::ScrollOffsetAnimationCurve), shared by the
    // editor and the rendered view: each notch moves 3 lines of 40px towards a
    // running target, the animation gets shorter as the outstanding distance
    // grows, and a notch landing mid-animation carries the current velocity
    // into the new curve, so sustained spinning keeps picking up speed.
    component SmoothWheelScroll: FrameAnimation {
        id: wheelScroll
        property Flickable flick
        property real wheelStep: 0
        property real textScale: 1
        running: false

        property real startY: 0
        property real targetY: 0
        property real duration: 0.2
        // Cubic bezier easing; ease-in-out (0.42, 0, 0.58, 1) for a fresh
        // scroll, with y1 tilted on retarget so the curve's initial slope
        // matches the velocity it inherits.
        property real cx1: 0.42
        property real cy1: 0
        readonly property real cx2: 0.58
        readonly property real cy2: 1

        onTriggered: {
            var x = elapsedTime / duration;
            if (x >= 1) {
                flick.contentY = snapToPixel(targetY);
                stop();
                return;
            }
            flick.contentY = snapToPixel(
                startY + (targetY - startY) * curveY(solveCurve(x)));
        }

        function begin(from, to, dur, slope) {
            startY = from;
            targetY = to;
            duration = dur;
            cx1 = 0.42;
            cy1 = 0.42 * Math.max(-1000, Math.min(1000, slope));
            restart();
        }

        function retarget(newTarget) {
            var s = solveCurve(Math.min(1, elapsedTime / duration));
            var pos = startY + (targetY - startY) * curveY(s);
            var delta = newTarget - pos;
            if (Math.abs(delta) < 0.5) {
                flick.contentY = newTarget;
                stop();
                return;
            }

            var velocity = curveDY(s) / Math.max(1e-6, curveDX(s))
                * (targetY - startY) / duration;
            var dur = wheelDuration(delta);
            // When already moving faster than the eased curve would, bound
            // the duration by the time to target at the current velocity;
            // the 2.5x covers the ease-out tail.
            if (velocity !== 0 && delta / velocity > 0)
                dur = Math.min(dur, delta / velocity * 2.5);
            begin(pos, newTarget, dur, velocity * dur / delta);
        }

        // Cubic bezier through (0,0), (cx1,cy1), (cx2,cy2), (1,1),
        // evaluated by Newton-solving the curve parameter from x.
        function curveX(s) { return 3 * s * (1 - s) * ((1 - s) * cx1 + s * cx2) + s * s * s; }
        function curveY(s) { return 3 * s * (1 - s) * ((1 - s) * cy1 + s * cy2) + s * s * s; }
        function curveDX(s) { return 3 * (1 - s) * (1 - s) * cx1 + 6 * (1 - s) * s * (cx2 - cx1) + 3 * s * s * (1 - cx2); }
        function curveDY(s) { return 3 * (1 - s) * (1 - s) * cy1 + 6 * (1 - s) * s * (cy2 - cy1) + 3 * s * s * (1 - cy2); }

        function solveCurve(x) {
            var s = x;
            for (var i = 0; i < 8; ++i) {
                var error = curveX(s) - x;
                if (Math.abs(error) < 0.001)
                    break;
                var d = curveDX(s);
                if (Math.abs(d) < 1e-6)
                    break;
                s = Math.max(0, Math.min(1, s - error / d));
            }
            return s;
        }

        function maxContentY() {
            return Math.max(0, flick.contentHeight - flick.height);
        }

        function clamp(y) {
            return Math.max(0, Math.min(maxContentY(), y));
        }

        // Whole device pixels keep natively hinted glyphs from re-rasterizing
        // mid-animation, which reads as shimmer.
        function snapToPixel(y) {
            return Math.round(y * Screen.devicePixelRatio) / Screen.devicePixelRatio;
        }

        // Chromium's inverse-delta duration: 200ms for a single notch,
        // ramping down to 100ms once 480px are outstanding.
        function wheelDuration(delta) {
            var pixels = Math.abs(delta) / textScale;
            return Math.max(6, Math.min(12, 14 - pixels / 60)) / 60;
        }

        function scrollByWheel(wheel) {
            // High-resolution wheels report fractional notches; feed those
            // through the same animated path, like Chromium does for every
            // wheel-source event.
            var notches = wheel.angleDelta.y / 120;
            if (notches === 0)
                return;

            if (running) {
                retarget(clamp(targetY - notches * wheelStep));
                return;
            }

            var target = clamp(flick.contentY - notches * wheelStep);
            if (target !== flick.contentY)
                begin(flick.contentY, target, wheelDuration(target - flick.contentY), 0);
        }
    }

    // A tooltip that names the link under the pointer, shared by the source
    // editor and the rendered view.
    component LinkToolTip: ToolTip {
        id: linkToolTip
        property string linkUrl
        property string labelObjectName
        property color panelColor
        property color foregroundColor
        property string fontFamily
        property int fontPixelSize: 12
        property real maxWidth: 0

        visible: linkUrl.length > 0
        contentItem: Label {
            objectName: linkToolTip.labelObjectName
            // A destination is document text; AutoText would render one that
            // looks like HTML instead of showing it.
            textFormat: Text.PlainText
            text: linkToolTip.linkUrl
            color: linkToolTip.foregroundColor
            font.family: linkToolTip.fontFamily
            font.pixelSize: linkToolTip.fontPixelSize
            elide: Text.ElideMiddle
        }
        background: Rectangle {
            color: linkToolTip.panelColor
        }
        width: Math.min(implicitWidth, linkToolTip.maxWidth)
    }

    onVisibilityChanged: {
        if (visibility !== Window.Hidden && visibility !== Window.Minimized)
            lastWindowVisibility = visibility;
    }

    Material.theme: darkMode ? Material.Dark : Material.Light
    Material.accent: backend.themeAccent
    color: pageColor

    onClosing: function(close) {
        if (closeConfirmed || !backend.modified)
            return;

        close.accepted = false;
        pendingAction = "close";
        if (!unsavedChangesDialog.opened)
            unsavedChangesDialog.open();
    }

    function requestOpen(url) {
        if (!backend.modified) {
            backend.open(url);
            return;
        }
        pendingOpenUrl = url;
        pendingAction = "open";
        unsavedChangesDialog.open();
    }

    function completePendingAction() {
        var action = pendingAction;
        pendingAction = "";
        if (action === "close") {
            closeConfirmed = true;
            close();
        } else if (action === "open") {
            backend.open(pendingOpenUrl);
        }
    }

    FontMetrics {
        id: writerFontMetrics
        font.family: backend.editorFont
        font.pixelSize: win.editorFontPixelSize
    }

    // Every hardcoded size in the interface is expressed at text scale 1.
    function scaledSize(pixels) {
        return Math.max(1, Math.round(pixels * win.textScale));
    }

    // Ctrl+wheel changes the text size, as it does in a browser. A wheel
    // notch is a whole step, but a touchpad trickles in pixels, so bank the
    // fractions and step once a whole one is scrolled. Edit and view share
    // the bank, so switching modes never loses a partial notch.
    property real zoomNotches: 0

    function zoomByWheel(wheel) {
        // Finger scrolling synthesizes an angleDelta too, so pixelDelta is
        // the one to test first, as in the scrolling handlers.
        var notches = wheel.pixelDelta.y !== 0
            ? wheel.pixelDelta.y / 50
            : wheel.angleDelta.y / 120;
        if (zoomNotches * notches < 0)
            zoomNotches = 0;

        zoomNotches += notches;
        while (zoomNotches >= 1) {
            backend.increaseTextSize();
            zoomNotches -= 1;
        }
        while (zoomNotches <= -1) {
            backend.decreaseTextSize();
            zoomNotches += 1;
        }
    }

    function toggleFullScreen() {
        win.visibility = win.visibility === Window.FullScreen
            ? Window.Windowed
            : Window.FullScreen;
    }

    // Keep the reader inside the rendered page after its height changes. A
    // reload rebuilds the document lazily, so the Flickable can still hold the
    // old height when the file arrives; its onContentHeightChanged handler
    // clamps again once the new height lands.
    function clampViewScroll() {
        viewFlick.clampScroll();
    }

    // Switch between the source editor and the rendered view, keeping the
    // reader roughly where they were. The rendered view paints only what its
    // Flickable shows, so this stays cheap for long documents.
    function setEditMode(edit) {
        edit = !!edit;
        // Search acts on the editor, which view mode hides, so its bar must
        // not stay open over the rendered document.
        if (!edit && win.searchOpen)
            win.closeSearch();
        if (editMode === edit)
            return;

        if (edit) {
            var viewSpan = viewFlick.maxContentY();
            var viewRatio = viewSpan > 0 ? viewFlick.contentY / viewSpan : 0;
            editMode = true;
            Qt.callLater(function() {
                var editSpan = Math.max(0, editorFlick.contentHeight - editorFlick.height);
                editorFlick.scrollTo(Math.round(viewRatio * editSpan));
                // Ctrl+F switches to edit and then opens the search bar, whose
                // field must keep the focus this would otherwise take.
                if (!win.searchOpen)
                    editor.forceActiveFocus();
            });
        } else {
            var editSpan = Math.max(0, editorFlick.contentHeight - editorFlick.height);
            var editRatio = editSpan > 0 ? editorFlick.contentY / editSpan : 0;
            editMode = false;
            if (!win.searchOpen)
                viewFlick.forceActiveFocus();
            Qt.callLater(function() {
                viewFlick.scrollTo(Math.round(editRatio * viewFlick.maxContentY()));
            });
        }
    }

    // Return the keyboard to whichever document the writer is looking at.
    function focusActiveView() {
        if (win.editMode)
            editor.forceActiveFocus();
        else
            viewFlick.forceActiveFocus();
    }

    // Only the search field and the next and previous controls select a
    // match. When the document changes underneath, the matches follow along
    // without taking the writer's caret.
    function updateSearch(selectMatch) {
        searchDelay.stop();
        var previous = searchMatchIndex >= 0 ? searchMatches[searchMatchIndex] : 0;
        searchMatches = backend.searchMatches(searchField.text);
        searchMatchIndex = selectMatch ? (searchMatches.length > 0 ? 0 : -1)
                                       : matchAtOrAfter(previous);
        showSearchMatch(selectMatch);
    }

    function matchAtOrAfter(position) {
        for (var i = 0; i < searchMatches.length; ++i) {
            if (searchMatches[i] >= position)
                return i;
        }
        return searchMatches.length > 0 ? 0 : -1;
    }

    function showSearchMatch(selectMatch) {
        var start = searchMatchIndex >= 0 ? searchMatches[searchMatchIndex] : -1;
        searchUpdating = true;
        backend.setSearchHighlight(searchField.text, start);
        if (selectMatch && start >= 0) {
            editor.select(start, start + searchField.text.length);
            editorFlick.ensureCursorVisible();
        }
        searchUpdating = false;
    }

    // Typing in the search field waits for a pause before searching, so
    // anything that acts on the matches catches up with the field first.
    function flushSearch() {
        if (searchDelay.running)
            updateSearch(true);
    }

    function moveSearch(direction) {
        // A pending search lands on its first match, which is where the
        // writer meant to go, rather than one past it.
        if (searchDelay.running) {
            updateSearch(true);
            return;
        }
        if (searchMatches.length === 0)
            return;
        searchMatchIndex = (searchMatchIndex + direction + searchMatches.length)
                           % searchMatches.length;
        showSearchMatch(true);
    }

    // The matches stop following the field and the text while the bar is
    // closed, and a search still waiting for a pause is dropped on closing,
    // so opening the bar searches again for what the field holds.
    function openSearch(withReplace) {
        searchOpen = true;
        if (withReplace)
            replaceOpen = true;
        searchField.forceActiveFocus();
        searchField.selectAll();
        // A search still waiting in an open bar lands on its first match.
        updateSearch(searchDelay.running);
    }

    function closeSearch() {
        searchDelay.stop();
        // Hand focus to the editor before hiding the bar. Hiding the field
        // that holds focus leaves the input method with nothing focused for
        // a moment, and fcitx5 can then miss the next Ctrl+F.
        Qt.inputMethod.reset();
        win.focusActiveView();
        searchOpen = false;
        searchUpdating = true;
        backend.setSearchHighlight("", -1);
        editor.deselect();
        searchUpdating = false;
        replaceOpen = false;
    }

    // Restyling a large document for each letter typed makes typing a word
    // stall, so the search waits until the typing pauses.
    Timer {
        id: searchDelay
        interval: 150
        onTriggered: win.updateSearch(true)
    }

    Shortcut {
        sequence: "Ctrl+S"
        onActivated: backend.save()
    }

    Shortcut {
        sequence: "Ctrl+H"
        onActivated: {
            win.setEditMode(true);
            win.openSearch(true);
        }
    }

    Shortcut {
        sequence: "Ctrl+B"
        context: Qt.WindowShortcut
        enabled: win.editMode
        onActivated: editor.wrapSelection("**")
    }

    Shortcut {
        sequence: "Ctrl+I"
        context: Qt.WindowShortcut
        enabled: win.editMode
        onActivated: editor.wrapSelection("*")
    }

    Shortcut {
        sequence: "Ctrl+Shift+X"
        context: Qt.WindowShortcut
        enabled: win.editMode
        onActivated: editor.wrapSelection("~~")
    }

    Shortcut {
        sequence: "Ctrl+K"
        context: Qt.WindowShortcut
        enabled: win.editMode
        onActivated: editor.insertLink()
    }

    Shortcut {
        sequence: "Ctrl+E"
        onActivated: win.setEditMode(!win.editMode)
    }

    Shortcut {
        sequences: ["Ctrl+?", "Ctrl+/", "F1"]
        onActivated: shortcutsDialog.open()
    }

    Shortcut {
        // Ctrl++ is a different shortcut to Qt, not a shifted Ctrl+=, and it is
        // the only one a layout that puts + on its own key can reach.
        sequences: ["Ctrl+=", "Ctrl++"]
        onActivated: backend.increaseTextSize()
    }

    Shortcut {
        sequence: "Ctrl+-"
        onActivated: backend.decreaseTextSize()
    }

    Shortcut {
        sequence: "Ctrl+0"
        onActivated: backend.resetTextSize()
    }

    Shortcut {
        sequence: "Ctrl+O"
        onActivated: backend.openDialog()
    }

    Shortcut {
        sequence: "Ctrl+N"
        onActivated: backend.newWindow()
    }

    Shortcut {
        sequence: "Ctrl+Shift+S"
        onActivated: backend.saveAsDialog()
    }

    Shortcut {
        sequence: "Ctrl+P"
        onActivated: backend.printDocument()
    }

    Shortcut {
        sequence: "Ctrl+Shift+C"
        onActivated: backend.copyAsHtml()
    }

    Shortcut {
        sequences: ["Meta+F", "F11"]
        onActivated: toggleFullScreen()
    }

    Shortcut {
        sequence: "Ctrl+Z"
        context: Qt.WindowShortcut
        enabled: win.editMode
        onActivated: editor.undo()
    }

    Shortcut {
        sequences: ["Ctrl+Shift+Z", "Ctrl+Y"]
        context: Qt.WindowShortcut
        enabled: win.editMode
        onActivated: editor.redo()
    }

    Shortcut {
        sequence: "Ctrl+F"
        onActivated: {
            win.setEditMode(true);
            win.openSearch(false);
        }
    }

    Shortcut {
        sequence: "Ctrl+G"
        enabled: win.searchOpen
        onActivated: win.moveSearch(1)
    }

    Connections {
        target: backend

        function onOpenDialogRequested() {
            if (typeof filePicker !== "undefined" && filePicker)
                filePicker.openFile(backend.suggestedOpenDirectory());
        }

        function onSaveDialogRequested(suggestedUrl) {
            if (typeof filePicker !== "undefined" && filePicker)
                filePicker.saveFile(suggestedUrl);
        }

        function onSaveSucceeded() {
            // The saved path is the file this window now represents, whether
            // the save created a new file or moved it with Save As. A later
            // reload must keep the writer's mode instead of opening it anew.
            win.openedFileUrl = backend.fileUrl;
            // Only a save the writer chose in the prompt carries out the
            // pending close or open, never an auto-save that lands meanwhile.
            const confirmed = win.awaitingPendingSave;
            win.awaitingPendingSave = false;
            if (confirmed && win.pendingAction !== "")
                win.completePendingAction();
        }

        // A command-line file that does not exist yet starts empty, but the
        // window already represents its path. Once the file is written,
        // reloading it is the same document, not a new one.
        function onNewFileStarted() {
            win.openedFileUrl = backend.fileUrl;
        }

        // Inserting the file leaves the caret at its end; start at the top.
        function onFileOpened() {
            const text = backend.documentText();
            const fileUrl = backend.fileUrl;
            // A reload of the file already on screen keeps the reader in the
            // mode and place they chose; a different file opens as a rendered
            // page at the top.
            const reloading = win.openedFileUrl === fileUrl;
            win.openedFileUrl = fileUrl;
            editor.cursorPosition = 0;
            editorFlick.scrollTo(0);
            // An empty file is a place to start writing, never a rendered
            // page.
            if (text.trim().length === 0) {
                win.setEditMode(true);
                viewFlick.scrollTo(0);
            } else if (reloading) {
                // Keep the writer's mode and, in view mode, their place in
                // the document. A shorter document clamps when its rebuilt
                // height reaches the Flickable instead of jumping to the top.
                if (!win.editMode)
                    win.clampViewScroll();
            } else {
                // A newly opened filled file is a page to read.
                win.setEditMode(false);
                viewFlick.scrollTo(0);
            }
            if (win.searchOpen) {
                win.searchMatchIndex = -1;
                win.updateSearch(false);
            }
        }

        function onSaveFailed() {
            // A failed save leaves the document as it was, so the close or
            // open it was for is off; a later save must not carry it out.
            win.awaitingPendingSave = false;
            win.pendingAction = "";
        }

        function onExternalChangeDetected(deleted, locallyModified) {
            externalChangeDialog.deleted = deleted;
            externalChangeDialog.locallyModified = locallyModified;
            externalChangeDialog.open();
        }
    }

    Connections {
        target: typeof filePicker !== "undefined" ? filePicker : null

        function onOpenSelected(url) {
            win.requestOpen(url);
        }

        function onSaveSelected(url) {
            backend.saveAs(url);
        }

        function onCancelled(forSave) {
            if (forSave) {
                win.awaitingPendingSave = false;
                win.pendingAction = "";
            }
        }

        function onFailed(message, forSave) {
            if (forSave) {
                win.awaitingPendingSave = false;
                win.pendingAction = "";
            }
            backend.setStatus(message);
        }
    }

    UnsavedChangesDialog {
        id: unsavedChangesDialog
        objectName: "unsavedChangesDialog"
        fileName: backend.fileName
        darkMode: win.darkMode
        pageColor: win.pageColor
        textScale: win.textScale
        textColor: win.textColor
        strongTextColor: win.textColor
        activeButtonColor: backend.themeAccent
        activeButtonLabelColor: backend.themeAccentForeground
        containerWidth: win.width
        containerHeight: win.height

        // Discard must still mean discard, so nothing is auto-saved while
        // the writer decides.
        onAboutToShow: backend.holdAutoSave(true)
        onClosed: backend.holdAutoSave(false)

        onDiscardRequested: {
            backend.discardRecovery();
            win.completePendingAction();
        }

        onSaveRequested: {
            win.awaitingPendingSave = true;
            backend.save();
        }
        onCancelRequested: win.pendingAction = ""
    }

    ExternalChangeDialog {
        id: externalChangeDialog
        darkMode: win.darkMode
        pageColor: win.pageColor
        textScale: win.textScale
        textColor: win.textColor
        strongTextColor: win.textColor
        activeButtonColor: backend.themeAccent
        activeButtonLabelColor: backend.themeAccentForeground
        containerWidth: win.width
        containerHeight: win.height

        onKeepRequested: backend.keepExternalVersion()
        onReloadRequested: backend.reloadFromDisk()
    }

    ShortcutsDialog {
        id: shortcutsDialog
        darkMode: win.darkMode
        pageColor: win.pageColor
        textScale: win.textScale
        textColor: win.textColor
        activeButtonColor: backend.themeAccent
        activeButtonLabelColor: backend.themeAccentForeground
        containerWidth: win.width
        containerHeight: win.height

        onClosed: win.focusActiveView()
    }

    // Right-to-left languages mirror the window; the Translator sets the
    // application's layout direction.
    Item {
        anchors.fill: parent
        LayoutMirroring.enabled: Qt.application.layoutDirection === Qt.RightToLeft
        LayoutMirroring.childrenInherit: true

        Flickable {
            id: editorFlick
            objectName: "editorScroll"
            anchors.fill: parent
            anchors.leftMargin: 24
            anchors.rightMargin: 24
            // Inset the scrolling area by the footer strip at both ends, so
            // scrolled text never runs under the footer buttons, status, or
            // word count, and stops just as far short of the top edge.
            anchors.topMargin: win.footerHeight
            anchors.bottomMargin: win.footerHeight
            visible: win.editMode
            clip: true
            contentWidth: width
            contentHeight: Math.max(height, editor.y + editor.implicitHeight + 220)
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: ScrollBar {
                policy: ScrollBar.AsNeeded
                // Wheel scrolling moves contentY directly rather than
                // flicking the Flickable, so the bar has to be told about
                // that activity; linger briefly after the last event.
                active: hovered || pressed || wheelScroll.running || scrollLinger.running
            }

            // Also lingers after paging through the document from the
            // keyboard, so the bar shows where the jump landed. Writing past
            // the bottom edge scrolls too, but leaves the bar hidden.
            Timer {
                id: scrollLinger
                objectName: "scrollLinger"
                interval: 600
            }

            // Flickable turns a wheel notch into a flick sized by the small
            // application font, which crawls next to a browser. Reproduce
            // Chromium's wheel physics instead, as the rendered view does.
            readonly property real wheelStep: win.scaledSize(120)

            SmoothWheelScroll {
                id: wheelScroll
                flick: editorFlick
                wheelStep: editorFlick.wheelStep
                textScale: win.textScale
            }

            WheelHandler {
                // Wayland compositors route every pointer's scroll through
                // one seat device that Qt classifies as a touchpad, so the
                // device type cannot tell a mouse wheel from two-finger
                // scrolling. Distinguish by event shape instead: discrete
                // wheel notches arrive with only angleDelta set, while
                // finger scrolling carries pixel-precise pixelDelta.
                acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                onWheel: function(wheel) {
                    if (wheel.modifiers & Qt.ControlModifier) {
                        editorFlick.zoomByWheel(wheel);
                        wheel.accepted = true;
                        return;
                    }

                    scrollLinger.restart();
                    if (wheel.pixelDelta.y !== 0)
                        editorFlick.scrollTo(editorFlick.clampContentY(editorFlick.contentY - wheel.pixelDelta.y));
                    else
                        editorFlick.scrollByWheel(wheel);
                    wheel.accepted = true;
                }
            }

            onMovementStarted: wheelScroll.stop()
            onContentYChanged: editor.hoveredLinkUrl = ""

            // Ctrl+wheel changes the text size, as it does in a browser. The
            // banking and stepping live on the window so the rendered view
            // zooms identically without its own copy of the logic.
            function zoomByWheel(wheel) {
                win.zoomByWheel(wheel);
            }

            function scrollByWheel(wheel) {
                wheelScroll.scrollByWheel(wheel);
            }

            function wheelDuration(delta) {
                return wheelScroll.wheelDuration(delta);
            }

            function clampContentY(y) {
                return wheelScroll.clamp(y);
            }

            // Whole device pixels keep natively hinted glyphs from
            // re-rasterizing mid-animation, which reads as shimmer.
            function snapToPixel(y) {
                return wheelScroll.snapToPixel(y);
            }

            // Jump to a position, abandoning any wheel animation still running.
            function scrollTo(y) {
                wheelScroll.stop();
                contentY = snapToPixel(y);
            }

            // Keep the editing caret within the viewport so writing past the
            // bottom edge scrolls the page along with the text.
            function ensureCursorVisible() {
                var margin = win.editorFontPixelSize * 2;
                var cursorTop = editor.y + editor.cursorRectangle.y;
                var cursorBottom = cursorTop + editor.cursorRectangle.height;
                var maxContentY = Math.max(0, contentHeight - height);

                if (cursorBottom + margin > contentY + height)
                    scrollTo(Math.min(maxContentY, cursorBottom + margin - height));
                else if (cursorTop - margin < contentY)
                    scrollTo(Math.max(0, cursorTop - margin));
            }

            TextEdit {
                id: editor
                objectName: "sourceEditor"
                x: Math.round((editorFlick.width - width) / 2)
                // The resting position counts from the window's top edge, so
                // take back the top inset the Flickable already adds.
                y: Math.max(0, Math.max(42, Math.round(win.height * 0.05)) - win.footerHeight)
                width: win.editorWidth
                height: Math.max(editorFlick.height - y - 96, implicitHeight + 20)
                text: ""
                textFormat: TextEdit.PlainText
                enabled: win.editMode
                wrapMode: TextEdit.Wrap
                selectByMouse: true
                persistentSelection: true
                activeFocusOnPress: true
                color: win.textColor
                selectedTextColor: win.selectionTextColor
                selectionColor: win.selectionFill
                font.family: backend.editorFont
                font.pixelSize: win.editorFontPixelSize
                font.weight: Font.Normal
                // Native rendering hints glyphs to the pixel grid, which is
                // crispest at whole scale factors but misplaces and unevenly
                // rasterizes glyphs at fractional ones (and goes stale when
                // the compositor delivers the fractional scale after the
                // first frame). Fall back to Qt's scalable renderer there.
                renderType: Screen.devicePixelRatio % 1 === 0 ? TextEdit.NativeRendering : TextEdit.QtRendering
                cursorDelegate: Rectangle {
                    width: 1
                    color: win.textColor
                }
                onCursorRectangleChanged: editorFlick.ensureCursorVisible()
                onCursorPositionChanged: backend.setCaretPosition(cursorPosition)
                onFontChanged: backend.documentFontChanged()

                // The document's own characters, where `text` turns non-breaking
                // spaces into spaces; read this for text that is written back.
                function rawText() {
                    return backend.documentText();
                }

                // One edit command, so a single undo takes the change back.
                function replaceText(start, end, replacement) {
                    backend.replaceRange(start, end, replacement);
                }

                function replaceSelectionWith(replacement) {
                    EditorMutations.replaceRange(editor, selectionStart, selectionEnd, replacement);
                }

                function wrapSelection(marker) {
                    forceActiveFocus();
                    EditorMutations.toggleWrap(editor, marker,
                                               backend.emphasisSpanAt(cursorPosition, marker));
                }

                function insertLink() {
                    forceActiveFocus();
                    var start = selectionStart;
                    var end = selectionEnd;
                    var selected = rawText().slice(start, end);
                    var url = backend.clipboardUrl();
                    var label = selected.length > 0 ? selected : qsTr("link text");
                    var markdown = markdownLink(label, url.length > 0 ? url : "https://");
                    var labelLength = escapeMarkdownLinkText(label).length;
                    if (selected.length === 0) {
                        EditorMutations.replaceRange(editor, start, end, markdown,
                                                     1, 1 + labelLength);
                    } else if (url.length === 0) {
                        EditorMutations.replaceRange(editor, start, end, markdown,
                                                     labelLength + 3,
                                                     markdown.length - 1);
                    } else {
                        EditorMutations.replaceRange(editor, start, end, markdown);
                    }
                }

                function smartReturn(softBreak) {
                    if (softBreak) {
                        replaceSelectionWith("\n");
                        return;
                    }
                    var start = selectionStart;
                    var end = selectionEnd;
                    var docText = text;
                    var lineStart = start > 0 ? docText.lastIndexOf("\n", start - 1) + 1 : 0;
                    if (backend.insideFence(start)) {
                        replaceSelectionWith("\n");
                        return;
                    }
                    // Raw, as its indentation is copied onto the next line.
                    var line = rawText().slice(lineStart, start);
                    var match = line.match(/^(\s*)([-+*]|\d+[.)]|>+)\s+(.*)$/);
                    if (match) {
                        if (match[3].length === 0) {
                            EditorMutations.replaceRange(editor, lineStart, end, "\n");
                        } else {
                            var marker = match[2];
                            if (/^\d/.test(marker))
                                marker = (parseInt(marker) + 1) + marker.slice(-1);
                            replaceSelectionWith("\n" + match[1] + marker + " ");
                        }
                        return;
                    }
                    // A new paragraph stands apart from the one above it by a
                    // blank line, which is the second break here. A line that
                    // is already blank has nothing to stand apart from, so
                    // that break would only be a gap nobody asked for.
                    // The break lands on what the selection leaves behind, which
                    // is not the caret's line when it was dragged right to left.
                    var head = docText.slice(lineStart, start);
                    var lineEnd = docText.indexOf("\n", end);
                    var rest = lineEnd < 0 ? docText.slice(end)
                                           : docText.slice(end, lineEnd);
                    if (/^\s*$/.test(head) && /^\s*$/.test(rest)) {
                        replaceSelectionWith("\n");
                        return;
                    }
                    replaceSelectionWith("\n\n");
                }

                // Tab nests the list items the caret or selection touches four
                // spaces deeper, and Shift+Tab lifts them back out by the same
                // step. Lines that are neither items, their indented
                // continuations, nor blank, and code fences, leave Tab alone.
                function indentListItems(outdent) {
                    // "* * *" and "- - -" are rules, not items.
                    var listItem = function(line) {
                        return /^[ \t]*(?:[-+*]|\d+[.)])[ \t]/.test(line)
                            && !/^ {0,3}([-*])([ \t]*\1){2,}[ \t]*$/.test(line);
                    };
                    // A tab runs to the next four-column stop.
                    var columns = function(line) {
                        return line.match(/^[ \t]*/)[0].split("").reduce(function(column, c) {
                            return c === "\t" ? column + 4 - column % 4 : column + 1;
                        }, 0);
                    };

                    // A selection that ends at the start of a line leaves it be.
                    // lastIndexOf would read -1 as 0, a newline right there.
                    var docText = text;
                    var start = selectionStart > 0 ? docText.lastIndexOf("\n", selectionStart - 1) + 1 : 0;
                    var end = docText.indexOf("\n", Math.max(start, selectionEnd - 1));
                    if (end < 0)
                        end = docText.length;
                    // A line separator breaks a line on screen as a newline does,
                    // and each line keeps the one it had.
                    var parts = rawText().slice(start, end).split(/(\n|\u2028)/);
                    var lines = parts.filter(function(part, i) { return i % 2 === 0; });
                    // The selection starts at an item and holds only lines that
                    // belong to one: other items, blanks, and indented lines.
                    // A fence indented under an item moves along with it whole;
                    // a selection that starts or ends inside code would split it.
                    var filled = lines.filter(function(line) { return /\S/.test(line); });
                    if (!listItem(filled[0] || "")
                        || filled.some(function(line) { return /^\S/.test(line) && !listItem(line); })
                        || backend.insideFence(start)
                        || backend.insideFence(end))
                        return false;

                    // Every line moves by the same step, so the nesting within
                    // the selection is kept. Four spaces nest under any marker
                    // up to "99.", and Shift+Tab lifts no further than the
                    // shallowest line can go.
                    var step = outdent ? -Math.min.apply(null, [4].concat(filled.map(columns))) : 4;
                    if (step === 0)
                        return true;
                    var moved = lines.map(function(line) {
                        var lead = line.match(/^[ \t]*/)[0];
                        return /\S/.test(line)
                            ? " ".repeat(columns(line) + step) + line.slice(lead.length)
                            : line;
                    });
                    var nested = moved.map(function(line, i) {
                        return i > 0 ? parts[2 * i - 1] + line : line;
                    }).join("");
                    var from = Math.max(start, selectionStart + moved[0].length - lines[0].length);
                    // Neither end of the selection leaves its line, even when
                    // the indent it sat in is gone.
                    var lastStart = start + nested.length - moved[moved.length - 1].length;
                    var to = Math.max(from, lastStart, selectionEnd + nested.length - (end - start));
                    var forward = cursorPosition === selectionEnd;
                    replaceText(start, end, nested);
                    select(forward ? from : to, forward ? to : from);
                    return true;
                }

                function escapeMarkdownLinkText(linkText) {
                    return linkText.replace(/\\/g, "\\\\")
                                   .replace(/\[/g, "\\[")
                                   .replace(/\]/g, "\\]");
                }

                function escapeMarkdownLinkDestination(linkUrl) {
                    return linkUrl.replace(/\\/g, "\\\\")
                                  .replace(/\(/g, "\\(")
                                  .replace(/\)/g, "\\)");
                }

                function markdownLink(label, url) {
                    return "[" + escapeMarkdownLinkText(label) + "]("
                        + escapeMarkdownLinkDestination(url) + ")";
                }

                function pasteClipboardUrlAsMarkdownLink() {
                    var start = selectionStart;
                    var end = selectionEnd;
                    if (start === end)
                        return false;

                    var url = backend.clipboardUrl();
                    if (url === "")
                        return false;

                    var selected = rawText().slice(start, end);
                    var leading = selected.match(/^\s*/)[0];
                    var trailing = selected.match(/\s*$/)[0];
                    var linkText = selected.slice(leading.length,
                                                  selected.length - trailing.length);
                    if (linkText === "")
                        return false;

                    replaceSelectionWith(leading + markdownLink(linkText, url) + trailing);
                    return true;
                }

                function pasteClipboardAsPlainText() {
                    var pastedText = backend.clipboardText();
                    if (pastedText.length > 0)
                        replaceSelectionWith(pastedText);
                }

                function moveCursorVisibly(direction) {
                    if (selectionStart !== selectionEnd) {
                        cursorPosition = direction > 0 ? selectionEnd : selectionStart;
                        return;
                    }

                    var pos = backend.cursorPositionStep(cursorPosition, direction);
                    cursorPosition = Math.max(0, Math.min(length, pos));
                }

                function movePage(direction, extendSelection) {
                    var pageStep = Math.max(win.editorFontPixelSize,
                                            editorFlick.height - win.editorFontPixelSize * 2);
                    var rect = cursorRectangle;
                    var targetY = rect.y + rect.height / 2 + direction * pageStep;
                    var target = positionAt(rect.x, Math.max(0, targetY));
                    if (extendSelection)
                        moveCursorSelection(target, TextEdit.SelectCharacters);
                    else
                        cursorPosition = target;
                }

                function deleteParagraphBreakBehindCursor() {
                    if (selectionStart !== selectionEnd || cursorPosition < 2)
                        return false;

                    // getText reads just the two characters, where text would
                    // copy the whole document on every Backspace.
                    if (getText(cursorPosition - 2, cursorPosition) !== "\n\n")
                        return false;

                    var start = cursorPosition - 2;
                    var docText = text;
                    var lineEnd = docText.indexOf("\n", cursorPosition);
                    var line = lineEnd < 0 ? docText.slice(cursorPosition)
                                           : docText.slice(cursorPosition, lineEnd);
                    // Something on the caret's line and the pair above it is a
                    // paragraph break and nothing else, either the one Return
                    // wrote to end a paragraph or the one the writer is now
                    // closing to join what it separates. Both breaks go.
                    if (/^\s*$/.test(line)) {
                        // On a blank line Return writes a single break, so up
                        // here the pair may be that break and one that was
                        // already in the document. Above a blank line Return
                        // writes a single break too, and so wrote neither of
                        // these.
                        var aboveStart = start > 0 ? docText.lastIndexOf("\n", start - 1) + 1 : 0;
                        var above = docText.slice(aboveStart, start);
                        if (/^\s*$/.test(above))
                            return false;
                        // Past that the two Returns leave the same text and the
                        // same caret, and no reading of either says which was
                        // pressed. What decides instead is that the gap is left
                        // standing: both breaks go only while a blank line of
                        // it survives them. The end of the document below the
                        // caret leaves it none...
                        if (lineEnd < 0)
                            return false;
                        // ...and so does the next paragraph, which the pair
                        // would otherwise be pulled up against.
                        var belowEnd = docText.indexOf("\n", lineEnd + 1);
                        var below = belowEnd < 0 ? docText.slice(lineEnd + 1)
                                                 : docText.slice(lineEnd + 1, belowEnd);
                        if (!/^\s*$/.test(below))
                            return false;
                    }

                    remove(start, cursorPosition);
                    cursorPosition = start;
                    return true;
                }

                Keys.priority: Keys.BeforeItem
                Keys.onPressed: function(event) {
                    var pasteKey = (event.key === Qt.Key_V)
                        && (event.modifiers & Qt.ControlModifier)
                        && !(event.modifiers & (Qt.AltModifier | Qt.MetaModifier | Qt.ShiftModifier));
                    var shiftInsert = (event.key === Qt.Key_Insert)
                        && (event.modifiers & Qt.ShiftModifier)
                        && !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier));
                    if (pasteKey || shiftInsert) {
                        if (!pasteClipboardUrlAsMarkdownLink())
                            pasteClipboardAsPlainText();
                        event.accepted = true;
                        return;
                    }

                    var pageKey = event.key === Qt.Key_PageDown || event.key === Qt.Key_PageUp;
                    var documentEdgeKey = (event.key === Qt.Key_Home || event.key === Qt.Key_End)
                        && (event.modifiers & Qt.ControlModifier);
                    if (pageKey || documentEdgeKey)
                        scrollLinger.restart();

                    var returnKey = event.key === Qt.Key_Return || event.key === Qt.Key_Enter;
                    var commandModifier = event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier);
                    if (returnKey && !commandModifier) {
                        smartReturn(event.modifiers & Qt.ShiftModifier);
                        event.accepted = true;
                    } else if (!commandModifier && event.key === Qt.Key_Backspace
                               && deleteParagraphBreakBehindCursor()) {
                        event.accepted = true;
                    } else if (event.matches(StandardKey.MoveToNextChar)) {
                        moveCursorVisibly(1);
                        event.accepted = true;
                    } else if (event.matches(StandardKey.MoveToPreviousChar)) {
                        moveCursorVisibly(-1);
                        event.accepted = true;
                    } else if (!commandModifier
                               && (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab)
                               && indentListItems(event.key === Qt.Key_Backtab
                                                  || (event.modifiers & Qt.ShiftModifier))) {
                        event.accepted = true;
                    } else if (!commandModifier
                               && (event.key === Qt.Key_PageDown || event.key === Qt.Key_PageUp)) {
                        movePage(event.key === Qt.Key_PageDown ? 1 : -1,
                                 event.modifiers & Qt.ShiftModifier);
                        event.accepted = true;
                    }
                }

                onTextChanged: {
                    hoveredLinkUrl = "";
                    if (win.searchUpdating)
                        return;
                    var contentChanged = backend.editorTextChanged();
                    if (win.searchOpen && contentChanged && !win.searchReplacing)
                        win.updateSearch(false);
                }

                Text {
                    anchors.left: parent.left
                    anchors.top: parent.top
                    text: "# " + qsTr("Start writing")
                    visible: editor.length === 0 && !editor.activeFocus
                    color: win.mutedColor
                    font.family: editor.font.family
                    font.pixelSize: editor.font.pixelSize
                    font.weight: editor.font.weight
                }

                property string hoveredLinkUrl: ""
                property real linkHoverX: 0
                property real linkHoverY: 0

                // positionAt() snaps to the nearest caret, even past the end of a
                // line, so only count a character the pointer is inside: the one
                // on either side of that caret, whichever way the text runs.
                function linkUrlUnder(x, y) {
                    var caret = positionAt(x, y);
                    for (var position = Math.max(0, caret - 1);
                         position <= caret && position < length; ++position) {
                        var box = positionToRectangle(position);
                        var next = positionToRectangle(position + 1);
                        // A hidden marker has no width; only a line's last
                        // character needs an estimate.
                        var edge = next.y === box.y
                            ? next.x : box.x + writerFontMetrics.averageCharacterWidth;
                        if (y >= box.y && y < box.y + box.height
                                && x >= Math.min(box.x, edge) && x < Math.max(box.x, edge))
                            return backend.linkUrlAt(position);
                    }
                    return "";
                }

                MouseArea {
                    anchors.fill: parent
                    acceptedButtons: Qt.NoButton
                    hoverEnabled: true
                    cursorShape: Qt.IBeamCursor
                    onPositionChanged: (mouse) => {
                        editor.linkHoverX = mouse.x;
                        editor.linkHoverY = mouse.y;
                        editor.hoveredLinkUrl = editor.linkUrlUnder(mouse.x, mouse.y);
                    }
                    onExited: editor.hoveredLinkUrl = ""
                }

                LinkToolTip {
                    linkUrl: editor.hoveredLinkUrl
                    labelObjectName: "linkTooltipText"
                    panelColor: win.panelColor
                    foregroundColor: win.textColor
                    fontFamily: backend.editorFont
                    fontPixelSize: win.scaledSize(12)
                    maxWidth: win.width - 32
                    x: editor.linkHoverX + 12
                    y: editor.linkHoverY + 20
                }

                Component.onCompleted: {
                    backend.attachDocument(textDocument);
                    forceActiveFocus();
                }
            }
        }

        // The rendered document. It sits under a transparent Flickable that
        // owns scrolling, so this item only paints the visible viewport.
        MarkdownView {
            id: markdownView
            objectName: "markdownView"
            anchors.fill: parent
            anchors.leftMargin: 24
            anchors.rightMargin: 24
            anchors.topMargin: win.footerHeight
            anchors.bottomMargin: win.footerHeight
            visible: !win.editMode
            text: win.editMode ? "" : backend.documentSnapshot
            baseUrl: backend.fileUrl
            fontFamily: backend.editorFont
            fontPixelSize: win.editorFontPixelSize
            textColor: win.textColor
            backgroundColor: win.pageColor
            accentColor: backend.themeAccent
            headerColor: win.panelColor
            selectionColor: win.selectionFill
            selectionTextColor: win.selectionTextColor
            borderColor: Qt.rgba(win.textColor.r, win.textColor.g, win.textColor.b, 0.18)
            columnWidth: win.editorWidth
            topMargin: Math.max(0, Math.max(42, Math.round(win.height * 0.05)) - win.footerHeight)
            scrollY: viewFlick.contentY
        }

        Flickable {
            id: viewFlick
            objectName: "viewScroll"
            anchors.fill: parent
            anchors.leftMargin: 24
            anchors.rightMargin: 24
            anchors.topMargin: win.footerHeight
            anchors.bottomMargin: win.footerHeight
            visible: !win.editMode
            focus: !win.editMode
            clip: true
            contentWidth: width
            contentHeight: Math.max(height, markdownView.contentHeight)
            boundsBehavior: Flickable.StopAtBounds
            // The rendered document rebuilds asynchronously, so the new
            // height may arrive after the reload. Clamp as soon as it does.
            onContentHeightChanged: if (!win.editMode) win.clampViewScroll()
            // A tooltip describes the link under the cursor, not the one that
            // has just scrolled away from it.
            onContentYChanged: {
                if (typeof viewSelect !== "undefined" && viewSelect)
                    viewSelect.clearLinkHover();
            }
            ScrollBar.vertical: ScrollBar {
                objectName: "viewScrollBar"
                policy: ScrollBar.AsNeeded
                // Wheel scrolling moves contentY directly rather than
                // flicking the Flickable, so the bar has to be told about
                // that activity too; linger briefly after the last event.
                active: hovered || pressed || viewScrollLinger.running
            }

            // Also lingers after paging through the document from the
            // keyboard, so the bar shows where the jump landed.
            Timer {
                id: viewScrollLinger
                objectName: "viewScrollLinger"
                interval: 600
            }

            SmoothWheelScroll {
                id: viewWheelScroll
                flick: viewFlick
                wheelStep: win.scaledSize(120)
                textScale: win.textScale
            }

            // The rendered page owns its scrolling limits, so callers such as
            // the window, the selection autoscroller and the key handlers do
            // not each repeat the same clamp arithmetic.
            function maxContentY() {
                return viewWheelScroll.maxContentY();
            }

            function clampScroll() {
                var maxY = maxContentY();
                if (contentY > maxY)
                    contentY = maxY;
            }

            // Jump to a position, abandoning any wheel animation still running.
            function scrollTo(y) {
                viewWheelScroll.stop();
                contentY = viewWheelScroll.snapToPixel(
                    Math.max(0, Math.min(maxContentY(), y)));
            }

            function scrollBy(delta) {
                scrollTo(contentY + delta);
            }

            function scrollByWheel(wheel) {
                viewWheelScroll.scrollByWheel(wheel);
            }

            // One handler over the whole Flickable, including the scrollbar
            // strip the selection mouse area leaves uncovered, gives the
            // rendered view the editor's wheel and Ctrl+wheel behavior.
            WheelHandler {
                acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                onWheel: function(wheel) {
                    if (typeof viewSelect !== "undefined" && viewSelect)
                        viewSelect.clearLinkHover();

                    if (wheel.modifiers & Qt.ControlModifier) {
                        win.zoomByWheel(wheel);
                        wheel.accepted = true;
                        return;
                    }

                    viewScrollLinger.restart();
                    if (wheel.pixelDelta.y !== 0)
                        viewFlick.scrollBy(-wheel.pixelDelta.y);
                    else
                        viewFlick.scrollByWheel(wheel);
                    wheel.accepted = true;
                }
            }

            Keys.onPressed: function(event) {
                var commandOnly = (event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier)) === Qt.ControlModifier
                        && !(event.modifiers & Qt.ShiftModifier);
                if (commandOnly && event.key === Qt.Key_A) {
                    markdownView.selectAll();
                    event.accepted = true;
                    return;
                }
                if (commandOnly && event.key === Qt.Key_C) {
                    markdownView.copySelection();
                    event.accepted = true;
                    return;
                }
                if (event.key === Qt.Key_Escape && markdownView.hasSelection) {
                    markdownView.clearSelection();
                    event.accepted = true;
                    return;
                }

                var page = Math.max(80, height * 0.85);
                if (event.key === Qt.Key_PageDown) {
                    scrollBy(page);
                } else if (event.key === Qt.Key_PageUp) {
                    scrollBy(-page);
                } else if (event.key === Qt.Key_Down) {
                    scrollBy(win.scaledSize(40));
                } else if (event.key === Qt.Key_Up) {
                    scrollBy(-win.scaledSize(40));
                } else if (event.key === Qt.Key_Home) {
                    scrollTo(0);
                } else if (event.key === Qt.Key_End) {
                    scrollTo(maxContentY());
                } else {
                    return;
                }
                viewScrollLinger.restart();
                event.accepted = true;
            }
        }

        // Selection for the rendered view. It sits above the Flickable so
        // mouse drags select text instead of scrolling. The right inset leaves
        // the scrollbar reachable; the Flickable's wheel handler serves both
        // the page and that strip.
        MouseArea {
            id: viewSelect
            objectName: "viewSelect"
            anchors.fill: parent
            anchors.leftMargin: 24
            anchors.rightMargin: 40
            anchors.topMargin: win.footerHeight
            anchors.bottomMargin: win.footerHeight
            visible: !win.editMode
            enabled: !win.editMode
            acceptedButtons: Qt.LeftButton
            hoverEnabled: true
            cursorShape: hoveredLinkUrl.length > 0 ? Qt.PointingHandCursor : Qt.IBeamCursor

            // Qt's doubleClicked signal arrives after the click's own press
            // and release, which would leave a press-to-release selection.
            // Count rapid clicks here instead and pass the count through, so
            // the second click selects a word and the third a paragraph.
            property int clickCount: 1
            property real lastClickX: 0
            property real lastClickY: 0
            property double lastClickAt: 0
            property real pressX: 0
            property real pressY: 0
            property string hoveredLinkUrl: ""
            property real linkHoverX: 0
            property real linkHoverY: 0
            property real dragX: 0
            property real dragY: 0

            // Pointer coordinates are mapped through both items so mirrored
            // layouts cannot shift the link under the cursor.
            function documentPoint(mouse) {
                return viewSelect.mapToItem(markdownView, mouse.x, mouse.y);
            }

            function clearLinkHover() {
                hoveredLinkUrl = "";
            }

            function updateLinkHover(mouse) {
                var point = documentPoint(mouse);
                linkHoverX = mouse.x;
                linkHoverY = mouse.y;
                hoveredLinkUrl = markdownView.linkAt(point.x, point.y);
            }

            function press(mouse) {
                var now = Date.now();
                var near = Math.abs(mouse.x - lastClickX) < win.scaledSize(6)
                        && Math.abs(mouse.y - lastClickY) < win.scaledSize(6);
                if (now - lastClickAt < 450 && near)
                    clickCount = Math.min(3, clickCount + 1);
                else
                    clickCount = 1;
                lastClickAt = now;
                lastClickX = mouse.x;
                lastClickY = mouse.y;
                pressX = mouse.x;
                pressY = mouse.y;
                var point = documentPoint(mouse);
                markdownView.beginSelection(point.x, point.y, clickCount);
            }

            // Keeps the page moving while the pointer rests above or below
            // the rendered page, extending the selection until release.
            function autoscroll() {
                if (!pressed || clickCount !== 1) {
                    dragScroll.stop();
                    return;
                }
                var offset = dragY < 0 ? dragY : (dragY > height ? dragY - height : 0);
                if (offset === 0) {
                    dragScroll.stop();
                    return;
                }
                // The further the pointer is dragged, the faster the page
                // moves, clamped so it never leaps under the reader's hand.
                var step = Math.max(1, Math.min(win.scaledSize(24),
                                                 Math.abs(offset) * 0.25));
                viewFlick.scrollBy(offset < 0 ? -step : step);
                viewScrollLinger.restart();
                var point = viewSelect.mapToItem(markdownView, dragX, dragY);
                markdownView.extendSelection(point.x, point.y);
            }

            Timer {
                id: dragScroll
                objectName: "viewDragScrollTimer"
                interval: 16
                repeat: true
                onTriggered: viewSelect.autoscroll()
            }

            onPressed: function(mouse) {
                // The Flickable owns view shortcuts, so a click in the page
                // must hand the keyboard back to it.
                viewFlick.forceActiveFocus();
                press(mouse);
            }

            onPositionChanged: function(mouse) {
                if (!pressed) {
                    updateLinkHover(mouse);
                    return;
                }
                // A drag is a selection, not a hover; do not leave a tooltip
                // behind while the pointer moves over the text.
                clearLinkHover();
                dragX = mouse.x;
                dragY = mouse.y;
                if (clickCount !== 1) {
                    dragScroll.stop();
                    return;
                }
                // Dragging past an edge keeps extending the selection while
                // the page follows, as a text editor would.
                var point = documentPoint(mouse);
                markdownView.extendSelection(point.x, point.y);
                if (mouse.y < 0 || mouse.y > height) {
                    if (!dragScroll.running)
                        dragScroll.start();
                } else {
                    dragScroll.stop();
                }
            }

            onReleased: function(mouse) {
                dragScroll.stop();
                var point = documentPoint(mouse);
                if (clickCount === 1) {
                    var href = markdownView.linkAt(point.x, point.y);
                    var moved = Math.abs(mouse.x - pressX) >= win.scaledSize(4)
                            || Math.abs(mouse.y - pressY) >= win.scaledSize(4);
                    markdownView.extendSelection(point.x, point.y);
                    // Only a clean click on a link opens it: a drag or a
                    // double/triple click keeps selecting instead.
                    if (href.length > 0 && !moved && !markdownView.hasSelection)
                        markdownView.openLink(href);
                }
            }

            onExited: clearLinkHover()
            onCanceled: {
                dragScroll.stop();
                clearLinkHover();
            }
            onVisibleChanged: {
                clearLinkHover();
                if (!visible)
                    dragScroll.stop();
            }

            LinkToolTip {
                objectName: "viewLinkTooltip"
                linkUrl: viewSelect.hoveredLinkUrl
                labelObjectName: "viewLinkTooltipText"
                panelColor: win.panelColor
                foregroundColor: win.textColor
                fontFamily: backend.editorFont
                fontPixelSize: win.scaledSize(12)
                maxWidth: win.width - 32
                x: viewSelect.linkHoverX + 12
                y: viewSelect.linkHoverY + 20
            }
        }

        Row {
            id: footerStatus
            anchors.left: parent.left
            anchors.bottom: parent.bottom
            anchors.leftMargin: 12
            anchors.bottomMargin: 10
            spacing: win.scaledSize(12)

            // Brighter while there are unsaved changes, as in Plain.
            FooterIconButton {
                objectName: "saveButton"
                iconName: "save"
                size: win.scaledSize(16)
                iconColor: backend.modified ? win.textColor : win.mutedColor
                opacity: backend.modified ? 0.9 : 0.55
                tooltip: qsTr("Save")
                tooltipColor: win.panelColor
                tooltipTextColor: win.textColor
                onClicked: backend.save()
            }

            FooterIconButton {
                objectName: "openButton"
                iconName: "open"
                size: win.scaledSize(16)
                iconColor: win.mutedColor
                opacity: 0.55
                tooltip: qsTr("Open")
                tooltipColor: win.panelColor
                tooltipTextColor: win.textColor
                onClicked: backend.openDialog()
            }

            FooterIconButton {
                objectName: "modeButton"
                iconName: win.editMode ? "view" : "edit"
                size: win.scaledSize(16)
                iconColor: win.mutedColor
                opacity: 0.55
                tooltip: win.editMode ? qsTr("View") : qsTr("Edit")
                tooltipColor: win.panelColor
                tooltipTextColor: win.textColor
                onClicked: win.setEditMode(!win.editMode)
            }

            FooterIconButton {
                id: fontButton
                objectName: "fontButton"
                iconName: "font"
                size: win.scaledSize(16)
                iconColor: win.mutedColor
                opacity: 0.55
                // Its tooltip would sit on the list it just opened.
                tooltip: fontPicker.opened ? "" : qsTr("Font")
                tooltipColor: win.panelColor
                tooltipTextColor: win.textColor
                onClicked: fontPicker.opened ? fontPicker.close() : fontPicker.open()
            }

            Label {
                text: backend.status
                color: win.mutedColor
                opacity: 0.55
                font.family: "IBM Plex Mono"
                font.pixelSize: win.scaledSize(11)
                visible: text !== ""
                elide: Text.ElideRight
                width: Math.min(360, win.width / 3)
                anchors.verticalCenter: parent.verticalCenter
            }
        }

        FontPicker {
            id: fontPicker
            objectName: "fontPicker"
            // Parented to its button, so a press on the button is not a press
            // outside that closes it only for the click to open it again.
            parent: fontButton
            // A popup is not mirrored with its parent, so it opens towards the
            // window's middle from the footer's end it sits at.
            x: Qt.application.layoutDirection === Qt.RightToLeft ? fontButton.width - width + 8 : -8
            y: -height - 10
            width: win.scaledSize(320)
            maximumHeight: Math.min(win.scaledSize(440), win.height - 80)
            fonts: backend.availableFonts
            currentFont: backend.editorFont
            defaultFont: "IBM Plex Mono"
            textScale: win.textScale
            panelColor: win.panelColor
            textColor: win.textColor
            mutedColor: win.mutedColor
            highlightColor: backend.themeAccent
            onFontChosen: function(family) { backend.editorFont = family; }
            onClosed: win.focusActiveView()
        }

        Label {
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.rightMargin: 12
            anchors.bottomMargin: 10
            text: qsTr("%n Words", "", backend.wordCount)
            color: win.mutedColor
            opacity: 0.75
            font.family: "IBM Plex Mono"
            font.pixelSize: win.scaledSize(11)
        }


        Pane {
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.topMargin: 12
            anchors.leftMargin: 12
            anchors.rightMargin: 12
            height: win.scaledSize(win.replaceOpen ? 104 : 56)
            visible: win.searchOpen
            z: 10
            leftPadding: 16
            rightPadding: 8
            topPadding: 0
            bottomPadding: 0
            Material.elevation: 8
            // Reaches here from either field or the buttons beside them.
            Keys.onEscapePressed: function(event) {
                win.closeSearch();
                event.accepted = true;
            }

            background: Rectangle {
                radius: 9
                color: win.panelColor
            }

            RowLayout {
                anchors.fill: parent
                spacing: 8

                Item {
                    Layout.fillWidth: true
                    Layout.fillHeight: true

                    TextInput {
                        id: searchField
                        objectName: "searchField"
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        height: win.replaceOpen ? parent.height / 2 : parent.height
                        verticalAlignment: TextInput.AlignVCenter
                        selectByMouse: true
                        activeFocusOnTab: true
                        color: win.textColor
                        selectionColor: win.selectionFill
                        selectedTextColor: win.selectionTextColor
                        font.pixelSize: win.scaledSize(17)
                        clip: true
                        onTextChanged: searchDelay.restart()
                        Keys.onReturnPressed: function(event) {
                            win.moveSearch((event.modifiers & Qt.ShiftModifier) ? -1 : 1);
                            event.accepted = true;
                        }
                    }

                    TextInput {
                        id: replaceField
                        objectName: "replaceField"
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        height: parent.height / 2
                        visible: win.replaceOpen
                        verticalAlignment: TextInput.AlignVCenter
                        selectByMouse: true
                        activeFocusOnTab: true
                        clip: true
                        color: win.textColor
                        selectionColor: win.selectionFill
                        selectedTextColor: win.selectionTextColor
                        font.pixelSize: win.scaledSize(17)
                        Keys.onReturnPressed: replaceCurrentButton.clicked()
                    }

                    Label {
                        anchors.verticalCenter: replaceField.verticalCenter
                        text: qsTr("Replace with")
                        visible: win.replaceOpen && replaceField.text.length === 0
                        color: win.mutedColor
                        font.pixelSize: win.scaledSize(17)
                    }

                    Label {
                        anchors.verticalCenter: searchField.verticalCenter
                        text: qsTr("Find")
                        visible: searchField.text.length === 0
                        color: win.mutedColor
                        font.pixelSize: win.scaledSize(17)
                    }
                }

                Label {
                    Layout.preferredWidth: win.scaledSize(58)
                    Layout.fillHeight: true
                    horizontalAlignment: Text.AlignHCenter
                    verticalAlignment: Text.AlignVCenter
                    text: win.searchMatches.length === 0
                        ? "0/0"
                        : (win.searchMatchIndex + 1) + "/" + win.searchMatches.length
                    color: win.darkMode ? win.textColor : "#62635f"
                    font.pixelSize: win.scaledSize(16)
                }

                Button {
                    id: replaceCurrentButton
                    objectName: "replaceButton"
                    visible: win.replaceOpen
                    text: qsTr("Replace")
                    onClicked: {
                        win.flushSearch();
                        if (win.searchMatchIndex < 0) return;
                        var start = win.searchMatches[win.searchMatchIndex];
                        var inserted;
                        win.searchReplacing = true;
                        try {
                            inserted = EditorMutations.replaceRange(editor, start,
                                                                    start + searchField.text.length,
                                                                    replaceField.text);
                        } finally {
                            win.searchReplacing = false;
                        }
                        // Carry on past what was just written, so a replacement
                        // the query also matches is not found again.
                        win.searchMatches = backend.searchMatches(searchField.text);
                        win.searchMatchIndex = win.matchAtOrAfter(start + inserted.length);
                        win.showSearchMatch(true);
                    }
                }

                Button {
                    objectName: "replaceAllButton"
                    visible: win.replaceOpen
                    text: qsTr("All")
                    onClicked: {
                        win.flushSearch();
                        var query = searchField.text;
                        if (query.length === 0 || win.searchMatches.length === 0) return;
                        backend.replaceAll(query, replaceField.text);
                    }
                }

                Rectangle {
                    Layout.preferredWidth: 1
                    Layout.preferredHeight: 34
                    color: win.darkMode ? "#6f6f62" : "#d5d56e"
                }

                SearchIconButton {
                    iconName: "up"
                    iconColor: win.darkMode ? win.textColor : "#62635f"
                    onClicked: win.moveSearch(-1)
                }

                SearchIconButton {
                    iconName: "down"
                    iconColor: win.darkMode ? win.textColor : "#62635f"
                    onClicked: win.moveSearch(1)
                }

                SearchIconButton {
                    iconName: "close"
                    iconColor: win.darkMode ? win.textColor : "#62635f"
                    onClicked: win.closeSearch()
                }
            }
        }
    }

    Component.onCompleted: {
        var geometry = backend.windowGeometry();
        if (geometry.x >= 0) x = geometry.x;
        if (geometry.y >= 0) y = geometry.y;
        width = geometry.width;
        height = geometry.height;
        if (geometry.maximized) showMaximized();
    }

    Component.onDestruction: {
        if (lastWindowVisibility !== Window.FullScreen)
            backend.saveWindowGeometry(x, y, width, height, lastWindowVisibility === Window.Maximized);
    }

}
