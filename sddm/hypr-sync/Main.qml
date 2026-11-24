import QtQuick
import QtQuick.Window
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Effects

Item {
    id: root
    width: 1920
    height: 1080

    LayoutMirroring.enabled: Qt.application.layoutDirection === Qt.RightToLeft
    LayoutMirroring.childrenInherit: true

    function cfg(key, fallback) {
        if (typeof config === "undefined" || !config)
            return fallback;
        var val = config[key];
        return (val !== undefined && val !== null && String(val).length > 0) ? String(val) : fallback;
    }

    readonly property color bgBase: cfg("BgBase", "#090708")
    readonly property color bgSurface: cfg("BgSurface", "#110C0E")
    readonly property color bgElevated: cfg("BgElevated", "#1A1215")
    readonly property color borderInactive: cfg("BorderInactive", "#3D0A0E")
    readonly property color accentPrimary: cfg("AccentPrimary", "#C81018")
    readonly property color accentSecondary: cfg("AccentSecondary", "#3D0A0E")
    readonly property color accentBright: cfg("AccentBright", "#F24455")
    readonly property color onAccent: cfg("OnAccent", "#EAE0E0")
    readonly property color textPrimary: cfg("TextPrimary", "#EAE0E0")
    readonly property color textSecondary: cfg("TextSecondary", "#A69295")
    readonly property color statusErr: cfg("StatusErr", "#F24455")
    readonly property string fontFamily: cfg("FontFamily", "JetBrainsMono Nerd Font")
    readonly property string themeName: cfg("ThemeName", "Noir Obsidian & Crimson")
    readonly property string bgRaw: cfg("Background", "")
    readonly property string bgSource: bgRaw.length === 0 ? "" : (bgRaw.startsWith("/") ? ("file://" + encodeURI(bgRaw)) : Qt.resolvedUrl(bgRaw))

    readonly property bool isPrimary: (typeof primaryScreen !== "undefined") ? Boolean(primaryScreen) : true
    readonly property real uiScale: Math.max(0.82, Math.min(1.12, root.height / 960.0))

    // Solid fallback base (all screens)
    Rectangle {
        anchors.fill: parent
        color: root.bgBase
    }

    // Full-bleed downscaled wallpaper + GPU-friendly MultiEffect blur (all screens)
    Image {
        id: bgImage
        anchors.fill: parent
        source: root.bgSource
        fillMode: Image.PreserveAspectCrop
        smooth: true
        asynchronous: true
        cache: true
        sourceSize: Qt.size(Math.max(1, Math.round(root.width)), Math.max(1, Math.round(root.height)))
        visible: false
    }

    MultiEffect {
        anchors.fill: bgImage
        source: bgImage
        visible: bgImage.status === Image.Ready
        blurEnabled: true
        blurMax: 32
        blur: 0.32
        blurMultiplier: 0.5
        autoPaddingEnabled: false
    }

    // Atmospheric obsidian vignette (all screens)
    Rectangle {
        anchors.fill: parent
        gradient: Gradient {
            GradientStop { position: 0.0; color: Qt.rgba(root.bgBase.r, root.bgBase.g, root.bgBase.b, 0.50) }
            GradientStop { position: 0.5; color: Qt.rgba(root.bgBase.r, root.bgBase.g, root.bgBase.b, 0.34) }
            GradientStop { position: 1.0; color: Qt.rgba(root.bgBase.r, root.bgBase.g, root.bgBase.b, 0.64) }
        }
    }

    // Instantiate interactive login UI strictly on primaryScreen to prevent multi-monitor focus contention
    Loader {
        id: primaryLoader
        anchors.fill: parent
        active: root.isPrimary
        sourceComponent: primaryUiComponent
    }

    Component {
        id: primaryUiComponent

        Item {
            id: uiOverlay
            anchors.fill: parent

            property bool loginError: false
            property bool loggingIn: false
            property string statusMessage: ""
            property date currentTime: new Date()
            property bool userSelectedSession: false
            readonly property bool capsOn: (typeof keyboard !== "undefined" && keyboard) ? Boolean(keyboard.capsLock) : false

            function focusInput() {
                if (typeof Qt !== "undefined" && Qt.inputMethod)
                    Qt.inputMethod.hide();
                if (passField)
                    passField.forceActiveFocus();
            }

            function clearEntry() {
                passField.text = "";
                loginError = false;
                statusMessage = "";
                if (sessionBox.popup.visible)
                    sessionBox.popup.close();
                if (userCombo.popup.visible)
                    userCombo.popup.close();
                focusInput();
            }

            function applyInitialSession() {
                if (userSelectedSession || sessionBox.count <= 0)
                    return;

                var lastIdx = (typeof sessionModel !== "undefined" && sessionModel && sessionModel.lastIndex !== undefined)
                    ? Number(sessionModel.lastIndex)
                    : -1;
                if (lastIdx >= 0 && lastIdx < sessionBox.count) {
                    sessionBox.currentIndex = lastIdx;
                    return;
                }

                var partialMatch = -1;
                for (var i = 0; i < sessionBox.count; ++i) {
                    var label = String(sessionBox.textAt(i) || "").trim().toLowerCase();
                    if (label === "hyprland") {
                        sessionBox.currentIndex = i;
                        return;
                    }
                    if (partialMatch === -1 && label.indexOf("hyprland") !== -1)
                        partialMatch = i;
                }
                sessionBox.currentIndex = (partialMatch >= 0) ? partialMatch : 0;
            }

            function triggerLogin() {
                if (loggingIn)
                    return;
                var user = (userCombo.currentText && userCombo.currentText.length > 0)
                    ? userCombo.currentText
                    : (typeof userModel !== "undefined" && userModel && userModel.lastUser ? userModel.lastUser : "");
                if (!user || passField.text.length === 0) {
                    focusInput();
                    return;
                }
                loggingIn = true;
                loginError = false;
                statusMessage = "";
                sddm.login(user, passField.text, sessionBox.currentIndex);
            }

            MouseArea {
                anchors.fill: parent
                acceptedButtons: Qt.LeftButton | Qt.RightButton
                onPressed: {
                    if (sessionBox.popup.visible)
                        sessionBox.popup.close();
                    if (userCombo.popup.visible)
                        userCombo.popup.close();
                    uiOverlay.focusInput();
                }
            }

            Timer {
                interval: 1000
                running: true
                repeat: true
                onTriggered: uiOverlay.currentTime = new Date()
            }

            Connections {
                target: (typeof sddm !== "undefined") ? sddm : null
                enabled: target !== null
                function onLoginFailed() {
                    uiOverlay.loggingIn = false;
                    uiOverlay.loginError = true;
                    uiOverlay.statusMessage = "Authentication failed";
                    passField.text = "";
                    shakeAnim.restart();
                    Qt.callLater(uiOverlay.focusInput);
                }
                function onLoginSucceeded() {
                    uiOverlay.loggingIn = true;
                    uiOverlay.loginError = false;
                    uiOverlay.statusMessage = "";
                }
            }

            Connections {
                target: root.Window.window
                enabled: target !== null
                function onActiveChanged() {
                    if (target && target.active && !sessionBox.popup.visible && !userCombo.popup.visible)
                        Qt.callLater(uiOverlay.focusInput);
                }
            }

            Component.onCompleted: {
                applyInitialSession();
                Qt.callLater(focusInput);
            }

            // Top-Center Hero Clock & Date
            ColumnLayout {
                id: clockBlock
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.top: parent.top
                anchors.topMargin: Math.max(28, root.height * 0.09)
                spacing: 8 * root.uiScale

                Text {
                    Layout.alignment: Qt.AlignHCenter
                    text: Qt.formatTime(uiOverlay.currentTime, "HH:mm")
                    color: root.textPrimary
                    font.family: root.fontFamily
                    font.pixelSize: Math.round(70 * root.uiScale)
                    font.weight: Font.Bold
                    renderType: Text.NativeRendering
                }

                Rectangle {
                    Layout.alignment: Qt.AlignHCenter
                    width: Math.round(48 * root.uiScale)
                    height: 2
                    radius: 1
                    color: root.accentPrimary
                }

                Text {
                    Layout.alignment: Qt.AlignHCenter
                    text: Qt.formatDate(uiOverlay.currentTime, "ddd, d MMM")
                    color: root.textSecondary
                    font.family: root.fontFamily
                    font.pixelSize: Math.round(15 * root.uiScale)
                    font.weight: Font.Medium
                    font.letterSpacing: 0.8
                }
            }

            // Centered Frosted Obsidian Glass Card
            Item {
                id: cardHolder
                anchors.centerIn: parent
                anchors.verticalCenterOffset: Math.round(28 * root.uiScale)
                width: Math.min(Math.round(390 * root.uiScale), root.width - 48)
                height: cardRect.implicitHeight

                Rectangle {
                    id: cardRect
                    width: parent.width
                    implicitHeight: cardCol.implicitHeight + Math.round(44 * root.uiScale)
                    radius: 14
                    color: Qt.rgba(root.bgSurface.r, root.bgSurface.g, root.bgSurface.b, 0.84)
                    border.width: 1.5
                    border.color: uiOverlay.loginError
                        ? root.statusErr
                        : (passField.activeFocus ? root.accentPrimary : root.borderInactive)

                    Behavior on border.color {
                        ColorAnimation { duration: 150 }
                    }

                    SequentialAnimation {
                        id: shakeAnim
                        NumberAnimation { target: cardRect; property: "x"; to: -10; duration: 45 }
                        NumberAnimation { target: cardRect; property: "x"; to: 10; duration: 55 }
                        NumberAnimation { target: cardRect; property: "x"; to: -6; duration: 45 }
                        NumberAnimation { target: cardRect; property: "x"; to: 6; duration: 45 }
                        NumberAnimation { target: cardRect; property: "x"; to: 0; duration: 40 }
                    }

                    ColumnLayout {
                        id: cardCol
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.leftMargin: Math.round(26 * root.uiScale)
                        anchors.rightMargin: Math.round(26 * root.uiScale)
                        spacing: Math.round(14 * root.uiScale)

                        // Subtle theme badge
                        Text {
                            Layout.alignment: Qt.AlignHCenter
                            text: root.themeName.toUpperCase()
                            color: root.textSecondary
                            font.family: root.fontFamily
                            font.pixelSize: Math.round(10 * root.uiScale)
                            font.weight: Font.DemiBold
                            font.letterSpacing: 1.4
                            elide: Text.ElideRight
                            Layout.maximumWidth: parent.width
                        }

                        // User display / selector (if >1 user)
                        ComboBox {
                            id: userCombo
                            Layout.fillWidth: true
                            Layout.preferredHeight: Math.round(38 * root.uiScale)
                            visible: (typeof userModel !== "undefined" && userModel && userModel.count > 1)
                            model: (typeof userModel !== "undefined") ? userModel : null
                            textRole: "name"
                            currentIndex: (typeof userModel !== "undefined" && userModel && userModel.lastIndex >= 0 && userModel.lastIndex < userModel.count) ? userModel.lastIndex : 0
                            font.family: root.fontFamily
                            font.pixelSize: Math.round(14 * root.uiScale)
                            KeyNavigation.tab: passField
                            KeyNavigation.backtab: sessionBox
                            onActivated: Qt.callLater(uiOverlay.focusInput)

                            background: Rectangle {
                                radius: 8
                                color: Qt.rgba(root.bgElevated.r, root.bgElevated.g, root.bgElevated.b, 0.92)
                                border.width: 1
                                border.color: userCombo.hovered || userCombo.popup.visible || userCombo.activeFocus ? root.accentPrimary : root.borderInactive
                            }

                            contentItem: Text {
                                leftPadding: 12
                                rightPadding: 28
                                text: userCombo.displayText
                                color: root.textPrimary
                                font: userCombo.font
                                verticalAlignment: Text.AlignVCenter
                                horizontalAlignment: Text.AlignHCenter
                                elide: Text.ElideRight
                            }

                            indicator: Text {
                                anchors.right: parent.right
                                anchors.rightMargin: 12
                                anchors.verticalCenter: parent.verticalCenter
                                text: "▾"
                                color: root.textSecondary
                                font.family: root.fontFamily
                                font.pixelSize: Math.round(12 * root.uiScale)
                            }

                            popup: Popup {
                                y: userCombo.height + 4
                                width: userCombo.width
                                padding: 4
                                onClosed: Qt.callLater(uiOverlay.focusInput)
                                background: Rectangle {
                                    radius: 8
                                    color: root.bgSurface
                                    border.width: 1
                                    border.color: root.accentPrimary
                                }
                                contentItem: ListView {
                                    implicitHeight: contentHeight
                                    model: userCombo.popup.visible ? userCombo.delegateModel : null
                                    clip: true
                                }
                            }

                            delegate: ItemDelegate {
                                width: userCombo.width - 8
                                highlighted: userCombo.highlightedIndex === index
                                contentItem: Text {
                                    text: model.name
                                    color: highlighted ? root.onAccent : root.textPrimary
                                    font.family: root.fontFamily
                                    font.pixelSize: Math.round(13 * root.uiScale)
                                    verticalAlignment: Text.AlignVCenter
                                    horizontalAlignment: Text.AlignHCenter
                                }
                                background: Rectangle {
                                    radius: 6
                                    color: highlighted ? root.accentPrimary : (hovered ? root.bgElevated : "transparent")
                                }
                            }
                        }

                        Text {
                            Layout.alignment: Qt.AlignHCenter
                            visible: !userCombo.visible
                            text: (typeof userModel !== "undefined" && userModel && userModel.lastUser) ? userModel.lastUser : "user"
                            color: root.textPrimary
                            font.family: root.fontFamily
                            font.pixelSize: Math.round(18 * root.uiScale)
                            font.weight: Font.Bold
                        }

                        // Input row: Passphrase field + Caps Lock badge + accent submit button
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Math.round(8 * root.uiScale)

                            TextField {
                                id: passField
                                Layout.fillWidth: true
                                Layout.preferredHeight: Math.round(42 * root.uiScale)
                                echoMode: TextInput.Password
                                passwordCharacter: "●"
                                inputMethodHints: Qt.ImhNoPredictiveText | Qt.ImhSensitiveData
                                placeholderText: "Enter passphrase..."
                                placeholderTextColor: Qt.rgba(root.textSecondary.r, root.textSecondary.g, root.textSecondary.b, 0.7)
                                color: root.textPrimary
                                selectionColor: root.accentPrimary
                                selectedTextColor: root.onAccent
                                font.family: root.fontFamily
                                font.pixelSize: Math.round(13 * root.uiScale)
                                verticalAlignment: TextInput.AlignVCenter
                                leftPadding: 14
                                rightPadding: uiOverlay.capsOn ? (capsBadge.width + 18) : 14
                                focus: true
                                activeFocusOnTab: true
                                KeyNavigation.tab: loginBtn
                                KeyNavigation.backtab: userCombo.visible ? userCombo : sessionBox

                                background: Rectangle {
                                    radius: 8
                                    color: Qt.rgba(root.bgElevated.r, root.bgElevated.g, root.bgElevated.b, 0.94)
                                    border.width: 1.5
                                    border.color: uiOverlay.loginError
                                        ? root.statusErr
                                        : (passField.activeFocus ? root.accentPrimary : root.borderInactive)
                                    Behavior on border.color {
                                        ColorAnimation { duration: 120 }
                                    }
                                }

                                Rectangle {
                                    id: capsBadge
                                    anchors.right: parent.right
                                    anchors.rightMargin: 10
                                    anchors.verticalCenter: parent.verticalCenter
                                    visible: uiOverlay.capsOn
                                    width: capsLabel.implicitWidth + 10
                                    height: Math.round(20 * root.uiScale)
                                    radius: 4
                                    color: Qt.rgba(root.accentPrimary.r, root.accentPrimary.g, root.accentPrimary.b, 0.22)
                                    border.width: 1
                                    border.color: root.accentBright

                                    Text {
                                        id: capsLabel
                                        anchors.centerIn: parent
                                        text: "CAPS"
                                        color: root.accentBright
                                        font.family: root.fontFamily
                                        font.pixelSize: Math.round(9 * root.uiScale)
                                        font.weight: Font.Bold
                                    }
                                }

                                onActiveFocusChanged: {
                                    if (typeof Qt !== "undefined" && Qt.inputMethod)
                                        Qt.inputMethod.hide();
                                }

                                onTextChanged: {
                                    if (uiOverlay.loginError && text.length > 0) {
                                        uiOverlay.loginError = false;
                                        uiOverlay.statusMessage = "";
                                    }
                                }

                                Keys.onReturnPressed: uiOverlay.triggerLogin()
                                Keys.onEnterPressed: uiOverlay.triggerLogin()
                                Keys.onEscapePressed: uiOverlay.clearEntry()
                                Component.onCompleted: Qt.callLater(uiOverlay.focusInput)
                            }

                            Button {
                                id: loginBtn
                                Layout.preferredWidth: Math.round(42 * root.uiScale)
                                Layout.preferredHeight: Math.round(42 * root.uiScale)
                                hoverEnabled: true
                                opacity: uiOverlay.loggingIn ? 0.72 : 1.0
                                KeyNavigation.tab: sessionBox
                                KeyNavigation.backtab: passField
                                onClicked: uiOverlay.triggerLogin()
                                Keys.onReturnPressed: uiOverlay.triggerLogin()
                                Keys.onEnterPressed: uiOverlay.triggerLogin()
                                Keys.onEscapePressed: uiOverlay.clearEntry()

                                background: Rectangle {
                                    radius: 8
                                    color: loginBtn.down
                                        ? root.accentSecondary
                                        : (loginBtn.hovered || loginBtn.activeFocus ? root.accentBright : root.accentPrimary)
                                    Behavior on color {
                                        ColorAnimation { duration: 120 }
                                    }
                                }

                                contentItem: Text {
                                    text: "→"
                                    color: root.onAccent
                                    font.family: root.fontFamily
                                    font.pixelSize: Math.round(16 * root.uiScale)
                                    font.weight: Font.Bold
                                    horizontalAlignment: Text.AlignHCenter
                                    verticalAlignment: Text.AlignVCenter
                                }
                            }
                        }

                        // Status / error line (Caps Lock has dedicated inline badge above)
                        Text {
                            Layout.alignment: Qt.AlignHCenter
                            visible: uiOverlay.statusMessage.length > 0
                            text: uiOverlay.statusMessage
                            color: root.statusErr
                            font.family: root.fontFamily
                            font.pixelSize: Math.round(11 * root.uiScale)
                            font.weight: Font.Medium
                        }
                    }
                }
            }

            // Bottom-Left: Minimal Session Picker Pill
            ComboBox {
                id: sessionBox
                anchors.left: parent.left
                anchors.bottom: parent.bottom
                anchors.leftMargin: Math.round(24 * root.uiScale)
                anchors.bottomMargin: Math.round(20 * root.uiScale)
                width: Math.round(220 * root.uiScale)
                height: Math.round(36 * root.uiScale)
                model: (typeof sessionModel !== "undefined") ? sessionModel : null
                textRole: "name"
                font.family: root.fontFamily
                font.pixelSize: Math.round(12 * root.uiScale)
                hoverEnabled: true
                KeyNavigation.tab: userCombo.visible ? userCombo : passField
                KeyNavigation.backtab: loginBtn
                onCountChanged: uiOverlay.applyInitialSession()
                onActivated: {
                    uiOverlay.userSelectedSession = true;
                    Qt.callLater(uiOverlay.focusInput);
                }

                background: Rectangle {
                    radius: 8
                    color: Qt.rgba(root.bgSurface.r, root.bgSurface.g, root.bgSurface.b, 0.82)
                    border.width: 1
                    border.color: sessionBox.hovered || sessionBox.popup.visible || sessionBox.activeFocus ? root.accentPrimary : root.borderInactive
                    Behavior on border.color {
                        ColorAnimation { duration: 120 }
                    }
                }

                contentItem: Text {
                    leftPadding: 12
                    rightPadding: 28
                    text: sessionBox.displayText.length > 0 ? sessionBox.displayText : "Hyprland"
                    color: root.textPrimary
                    font: sessionBox.font
                    verticalAlignment: Text.AlignVCenter
                    elide: Text.ElideRight
                }

                indicator: Text {
                    anchors.right: parent.right
                    anchors.rightMargin: 10
                    anchors.verticalCenter: parent.verticalCenter
                    text: "▴"
                    color: sessionBox.hovered ? root.accentBright : root.textSecondary
                    font.family: root.fontFamily
                    font.pixelSize: Math.round(12 * root.uiScale)
                }

                popup: Popup {
                    y: -height - 6
                    width: sessionBox.width
                    padding: 4
                    onClosed: Qt.callLater(uiOverlay.focusInput)
                    background: Rectangle {
                        radius: 8
                        color: root.bgSurface
                        border.width: 1.5
                        border.color: root.accentPrimary
                    }
                    contentItem: ListView {
                        implicitHeight: Math.min(contentHeight, 240)
                        model: sessionBox.popup.visible ? sessionBox.delegateModel : null
                        clip: true
                    }
                }

                delegate: ItemDelegate {
                    width: sessionBox.width - 8
                    highlighted: sessionBox.highlightedIndex === index
                    hoverEnabled: true
                    contentItem: Text {
                        text: model.name
                        color: highlighted ? root.onAccent : root.textPrimary
                        font.family: root.fontFamily
                        font.pixelSize: Math.round(12 * root.uiScale)
                        verticalAlignment: Text.AlignVCenter
                        elide: Text.ElideRight
                    }
                    background: Rectangle {
                        radius: 6
                        color: highlighted ? root.accentPrimary : (hovered ? root.bgElevated : "transparent")
                    }
                }
            }

            // Bottom-Right: Power Actions
            RowLayout {
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.rightMargin: Math.round(24 * root.uiScale)
                anchors.bottomMargin: Math.round(20 * root.uiScale)
                spacing: Math.round(8 * root.uiScale)

                Repeater {
                    model: [
                        { glyph: "󰤄", label: "Suspend", enabled: (typeof sddm !== "undefined" && sddm) ? sddm.canSuspend : true, fn: function() { sddm.suspend(); } },
                        { glyph: "󰜉", label: "Reboot",  enabled: (typeof sddm !== "undefined" && sddm) ? sddm.canReboot : true,  fn: function() { sddm.reboot(); } },
                        { glyph: "󰐥", label: "Power",   enabled: (typeof sddm !== "undefined" && sddm) ? sddm.canPowerOff : true, fn: function() { sddm.powerOff(); } }
                    ]

                    delegate: Button {
                        visible: modelData.enabled
                        hoverEnabled: true
                        activeFocusOnTab: false
                        Layout.preferredHeight: Math.round(36 * root.uiScale)
                        leftPadding: Math.round(12 * root.uiScale)
                        rightPadding: Math.round(12 * root.uiScale)
                        onClicked: modelData.fn()

                        background: Rectangle {
                            radius: 8
                            color: Qt.rgba(root.bgSurface.r, root.bgSurface.g, root.bgSurface.b, 0.82)
                            border.width: 1
                            border.color: parent.hovered ? root.accentPrimary : root.borderInactive
                            Behavior on border.color {
                                ColorAnimation { duration: 120 }
                            }
                        }

                        contentItem: Text {
                            text: modelData.glyph + " " + modelData.label
                            color: parent.hovered ? root.accentBright : root.textSecondary
                            font.family: root.fontFamily
                            font.pixelSize: Math.round(12 * root.uiScale)
                            font.weight: Font.Medium
                            horizontalAlignment: Text.AlignHCenter
                            verticalAlignment: Text.AlignVCenter
                        }
                    }
                }
            }
        }
    }
}
