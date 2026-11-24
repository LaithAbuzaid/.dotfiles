import QtQuick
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

    readonly property bool isPrimary: (typeof primaryScreen !== "undefined") ? primaryScreen : true
    readonly property real uiScale: Math.max(0.82, Math.min(1.12, root.height / 960.0))

    property bool loginError: false
    property string statusMessage: ""
    property date currentTime: new Date()

    function triggerLogin() {
        var user = (userCombo.currentText && userCombo.currentText.length > 0)
            ? userCombo.currentText
            : (typeof userModel !== "undefined" && userModel && userModel.lastUser ? userModel.lastUser : "");
        if (!user || passField.text.length === 0)
            return;
        loginError = false;
        statusMessage = "";
        sddm.login(user, passField.text, sessionBox.currentIndex);
    }

    Timer {
        interval: 1000
        running: true
        repeat: true
        onTriggered: root.currentTime = new Date()
    }

    Connections {
        target: sddm
        function onLoginFailed() {
            root.loginError = true;
            root.statusMessage = "Authentication failed";
            passField.text = "";
            passField.forceActiveFocus();
            shakeAnim.restart();
        }
        function onLoginSucceeded() {
            root.loginError = false;
            root.statusMessage = "";
        }
    }

    // Solid fallback base
    Rectangle {
        anchors.fill: parent
        color: root.bgBase
    }

    // Full-bleed wallpaper + MultiEffect blur
    Image {
        id: bgImage
        anchors.fill: parent
        source: root.bgSource
        fillMode: Image.PreserveAspectCrop
        smooth: true
        asynchronous: true
        visible: false
    }

    MultiEffect {
        anchors.fill: bgImage
        source: bgImage
        visible: bgImage.status === Image.Ready
        blurEnabled: true
        blurMax: 24
        blur: 0.28
        autoPaddingEnabled: false
    }

    // Atmospheric obsidian vignette
    Rectangle {
        anchors.fill: parent
        gradient: Gradient {
            GradientStop { position: 0.0; color: Qt.rgba(root.bgBase.r, root.bgBase.g, root.bgBase.b, 0.50) }
            GradientStop { position: 0.5; color: Qt.rgba(root.bgBase.r, root.bgBase.g, root.bgBase.b, 0.34) }
            GradientStop { position: 1.0; color: Qt.rgba(root.bgBase.r, root.bgBase.g, root.bgBase.b, 0.64) }
        }
    }

    // Primary screen UI overlay
    Item {
        id: uiOverlay
        anchors.fill: parent
        visible: root.isPrimary

        // Top-Center Hero Clock & Date
        ColumnLayout {
            id: clockBlock
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.top
            anchors.topMargin: Math.max(28, root.height * 0.09)
            spacing: 8 * root.uiScale

            Text {
                Layout.alignment: Qt.AlignHCenter
                text: Qt.formatTime(root.currentTime, "HH:mm")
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
                text: Qt.formatDate(root.currentTime, "ddd, d MMM")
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
                border.color: root.loginError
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
                        currentIndex: (typeof userModel !== "undefined" && userModel && userModel.lastIndex >= 0) ? userModel.lastIndex : 0
                        font.family: root.fontFamily
                        font.pixelSize: Math.round(14 * root.uiScale)

                        background: Rectangle {
                            radius: 8
                            color: Qt.rgba(root.bgElevated.r, root.bgElevated.g, root.bgElevated.b, 0.92)
                            border.width: 1
                            border.color: userCombo.hovered || userCombo.popup.visible ? root.accentPrimary : root.borderInactive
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

                    // Input row: Passphrase field + accent submit button
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Math.round(8 * root.uiScale)

                        TextField {
                            id: passField
                            Layout.fillWidth: true
                            Layout.preferredHeight: Math.round(42 * root.uiScale)
                            echoMode: TextInput.Password
                            passwordCharacter: "●"
                            inputMethodHints: Qt.ImhNoPredictiveText
                            placeholderText: "Enter passphrase..."
                            placeholderTextColor: Qt.rgba(root.textSecondary.r, root.textSecondary.g, root.textSecondary.b, 0.7)
                            color: root.textPrimary
                            selectionColor: root.accentPrimary
                            selectedTextColor: root.onAccent
                            font.family: root.fontFamily
                            font.pixelSize: Math.round(13 * root.uiScale)
                            verticalAlignment: TextInput.AlignVCenter
                            leftPadding: 14
                            rightPadding: 14
                            focus: true

                            background: Rectangle {
                                radius: 8
                                color: Qt.rgba(root.bgElevated.r, root.bgElevated.g, root.bgElevated.b, 0.94)
                                border.width: 1.5
                                border.color: root.loginError
                                    ? root.statusErr
                                    : (passField.activeFocus ? root.accentPrimary : root.borderInactive)
                                Behavior on border.color {
                                    ColorAnimation { duration: 120 }
                                }
                            }

                            onTextChanged: {
                                if (root.loginError && text.length > 0) {
                                    root.loginError = false;
                                    root.statusMessage = "";
                                }
                            }

                            Keys.onReturnPressed: root.triggerLogin()
                            Keys.onEnterPressed: root.triggerLogin()
                            Component.onCompleted: passField.forceActiveFocus()
                        }

                        Button {
                            id: loginBtn
                            Layout.preferredWidth: Math.round(42 * root.uiScale)
                            Layout.preferredHeight: Math.round(42 * root.uiScale)
                            hoverEnabled: true
                            onClicked: root.triggerLogin()

                            background: Rectangle {
                                radius: 8
                                color: loginBtn.down
                                    ? root.accentSecondary
                                    : (loginBtn.hovered ? root.accentBright : root.accentPrimary)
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

                    // Error / Caps Lock line
                    Text {
                        Layout.alignment: Qt.AlignHCenter
                        readonly property bool capsOn: (typeof keyboard !== "undefined" && keyboard) ? keyboard.capsLock : false
                        visible: root.statusMessage.length > 0 || capsOn
                        text: root.statusMessage.length > 0 ? root.statusMessage : "Caps Lock is active"
                        color: root.statusMessage.length > 0 ? root.statusErr : root.accentBright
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
            currentIndex: (typeof sessionModel !== "undefined" && sessionModel && sessionModel.lastIndex >= 0) ? sessionModel.lastIndex : 0
            font.family: root.fontFamily
            font.pixelSize: Math.round(12 * root.uiScale)
            hoverEnabled: true

            background: Rectangle {
                radius: 8
                color: Qt.rgba(root.bgSurface.r, root.bgSurface.g, root.bgSurface.b, 0.82)
                border.width: 1
                border.color: sessionBox.hovered || sessionBox.popup.visible ? root.accentPrimary : root.borderInactive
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
