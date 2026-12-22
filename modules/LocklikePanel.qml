pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import QtQuick.Effects
import M3Shapes
import Astra.Airlock
import "../services"
import "../components"

// Full Lockscreen-style Composite Login Panel matching Caelestia M3 Expressive design:
// - Left Column: Weather, Fetch (with distro logo & ANSI squircle palette), and Animated Logo
// - Center Column: Two-tone Clock, Date, Avatar, User switch button, Password Input, Session SplitButton
// - Right Column: M3-shaped Resources Chips and Quick Actions Hub (with M3 switches and power buttons)
// Zero borders, spacious 1344x756 card dimensions, exact Caelestia proportions.
Item {
    id: root

    signal dismissed()

    property string passwordBuffer: ""
    property string stateMsg: ""
    property bool   authFailed: false
    property string pendingPassword: ""
    property string authMethod: ""
    property bool   waitingForPassword: false
    property bool   testSimulating: false
    property int    testAuthDelay: 2500
    property int currentSessionIndex: SessionDiscovery.defaultIndex
    property int currentUserIndex: UserDiscovery.defaultIndex

    property string _dateStr: ""

    function _updateDate() {
        const d = new Date();
        const days = ["SUNDAY", "MONDAY", "TUESDAY", "WEDNESDAY",
                      "THURSDAY", "FRIDAY", "SATURDAY"];
        const months = ["JAN", "FEB", "MAR", "APR", "MAY", "JUN",
                        "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"];
        root._dateStr = days[d.getDay()] + " \u2022 " + d.getDate() + " " + months[d.getMonth()];
    }

    Timer {
        interval: 1000
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: root._updateDate()
    }

    readonly property var _usersList: JSON.parse(UserDiscovery.usersJson)
    readonly property var _sessionsList: JSON.parse(SessionDiscovery.sessionsJson)

    readonly property var _user: root._usersList.length > 0 && currentUserIndex >= 0 && currentUserIndex < root._usersList.length
        ? root._usersList[root.currentUserIndex] : null
    readonly property var _session: root._sessionsList.length > 0 && currentSessionIndex >= 0 && currentSessionIndex < root._sessionsList.length
        ? root._sessionsList[root.currentSessionIndex] : null

    function syncUserSession() {
        if (root._user) {
            root.currentSessionIndex = SessionDiscovery.sessionIndexForUser(root._user.username);
        } else {
            root.currentSessionIndex = SessionDiscovery.defaultIndex;
        }
    }

    onCurrentUserIndexChanged: syncUserSession()
    Component.onCompleted: syncUserSession()

    Connections {
        target: UserDiscovery
        function onDefaultIndexChanged() {
            root.currentUserIndex = UserDiscovery.defaultIndex;
            root.syncUserSession();
        }
    }

    Connections {
        target: SessionDiscovery
        function onDefaultIndexChanged() {
            root.syncUserSession();
        }
    }

    implicitWidth: panelCard.implicitWidth
    implicitHeight: panelCard.implicitHeight
    width: implicitWidth
    height: implicitHeight

    function handleKey(event) {
        if (userModal.isOpen) {
            if (event.key === Qt.Key_Escape) {
                userModal.isOpen = false;
                event.accepted = true;
                return;
            }
        }

        if (sessionSplitBtn.menuOpen) {
            if (event.key === Qt.Key_Escape) {
                sessionSplitBtn.menuOpen = false;
                event.accepted = true;
                return;
            }
        }

        if (root.testSimulating) {
            if (event.key === Qt.Key_Escape) {
                root._cancelSimulation();
            }
            event.accepted = true;
            return;
        }

        if (event.key === Qt.Key_Escape) {
            if (passwordBuffer.length > 0) {
                passwordBuffer = "";
            } else if (Greetd.available && Greetd.state === GreetdState.Authenticating) {
                Greetd.cancelSession();
                root._resetAuthState();
                stateMsgComponent.clear();
            } else {
                if (Greetd.available) Greetd.cancelSession();
                root._resetAuthState();
                root.dismissed();
            }
            event.accepted = true;
            return;
        }

        if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            _submit();
            event.accepted = true;
            return;
        }

        if (event.key === Qt.Key_Backspace) {
            passwordBuffer = event.modifiers & Qt.ControlModifier
                ? "" : passwordBuffer.slice(0, -1);
            event.accepted = true;
            return;
        }

        if (event.text && /^[^\x00-\x1F\x7F]+$/.test(event.text)) {
            passwordBuffer += event.text;
            event.accepted = true;
        }
    }

    onPasswordBufferChanged: {
        if (passwordBuffer.length > 0) {
            root.authFailed = false;
            stateMsgComponent.clear();
        }
    }

    function _detectAuthMethod(msg) {
        const lower = (msg || "").toLowerCase();
        if (lower.includes("finger") || lower.includes("fprint") || lower.includes("swipe"))
            return "fingerprint";
        if (lower.includes("face") || lower.includes("facial") || lower.includes("howdy") || lower.includes("visage") || lower.includes("camera"))
            return "face";
        return "";
    }

    function _isBiometricFailure(msg) {
        const lower = (msg || "").toLowerCase();
        return lower.includes("failed")
            || lower.includes("not recogn")
            || lower.includes("no match")
            || lower.includes("timed out")
            || lower.includes("timeout")
            || lower.includes("no face")
            || lower.includes("unknown error")
            || lower.includes("denied")
            || lower.includes("unable");
    }

    function _resetAuthState() {
        root.pendingPassword = "";
        root.waitingForPassword = false;
        root.authMethod = "";
    }

    function _failureMessage() {
        if (root.authMethod === "fingerprint")
            return qsTr("Fingerprint not recognised. Please try again or use password.");
        if (root.authMethod === "face")
            return qsTr("Face not recognised. Please try again or use password.");
        if (Greetd.hasFingerprint && Greetd.hasFaceAuth)
            return qsTr("Incorrect password. Please try again or use fingerprint or face.");
        if (Greetd.hasFingerprint)
            return qsTr("Incorrect password. Please try again or use fingerprint.");
        if (Greetd.hasFaceAuth)
            return qsTr("Incorrect password. Please try again or use face.");
        return qsTr("Incorrect password. Please try again.");
    }

    function _submit() {
        stateMsgComponent.clear();
        authFailed = false;
        if (!Greetd.available) {
            if (root.testSimulating) return;
            root.pendingPassword = root.passwordBuffer;
            root.passwordBuffer = "";
            root.testSimulating = true;
            testAuthTimer.restart();
            return;
        }

        if (root.passwordBuffer.length === 0 && root.pendingPassword.length === 0) {
            // Empty Enter triggers biometric auth (face/fingerprint) when configured in PAM
            if (!Greetd.hasBiometrics || Greetd.state === GreetdState.Authenticating) {
                return;
            }
            if (root._user) {
                if (Greetd.state !== GreetdState.Inactive) {
                    Greetd.cancelSession();
                }
                root.waitingForPassword = false;
                root.authMethod = Greetd.hasFaceAuth ? "face" : "fingerprint";
                stateMsgComponent.showInfo(
                    root.authMethod === "face"
                        ? qsTr("Scanning face…")
                        : qsTr("Place your finger on the reader…")
                );
                Greetd.createSession(root._user.username);
            }
            return;
        }

        const typedPassword = root.passwordBuffer.length > 0 ? root.passwordBuffer : root.pendingPassword;

        if (Greetd.state === GreetdState.Authenticating) {
            if (root.waitingForPassword) {
                root.waitingForPassword = false;
                root.authMethod = "password";
                root.passwordBuffer = "";
                root.pendingPassword = "";
                Greetd.respond(typedPassword);
            } else {
                // Biometric auth is still in flight; hold the password until greetd asks for it.
                root.pendingPassword = typedPassword;
                root.passwordBuffer = "";
            }
        } else {
            if (root._user) {
                if (Greetd.state !== GreetdState.Inactive) {
                    Greetd.cancelSession();
                }
                root.waitingForPassword = false;
                root.authMethod = Greetd.hasFaceAuth ? "face" : (Greetd.hasFingerprint ? "fingerprint" : "password");
                root.pendingPassword = typedPassword;
                root.passwordBuffer = "";
                Greetd.createSession(root._user.username);
            }
        }
    }

    function _cancelSimulation() {
        root.testSimulating = false;
        testAuthTimer.stop();
        root.pendingPassword = "";
        root.authFailed = false;
        stateMsgComponent.clear();
    }

    Timer {
        id: testAuthTimer
        interval: root.testAuthDelay
        repeat: false
        onTriggered: {
            root.testSimulating = false;
            root.handleAuthFailure("Incorrect password. Please try again.");
        }
    }

    function handleAuthFailure(rawMsg) {
        const failureMsg = root._failureMessage();
        root._resetAuthState();
        root.passwordBuffer = "";
        root.authFailed = true;

        if (Greetd.available && Greetd.state !== GreetdState.Inactive) {
            Greetd.cancelSession();
        }

        stateMsgComponent.triggerFailure(failureMsg);
    }

    Connections {
        target: Greetd
        function onAuthMessage(message, error, responseRequired, echoResponse) {
            if (responseRequired) {
                if (root.pendingPassword.length > 0) {
                    root.waitingForPassword = false;
                    root.authMethod = "password";
                    const pass = root.pendingPassword;
                    root.pendingPassword = "";
                    Greetd.respond(pass);
                } else {
                    root.waitingForPassword = true;
                    root.authMethod = "password";
                    if (!stateMsgComponent.msg) {
                        stateMsgComponent.showInfo(message && message.trim().length > 0
                            ? message
                            : qsTr("Enter your password to continue."));
                    }
                }
                return;
            }

            const detected = root._detectAuthMethod(message);
            if (detected.length > 0) {
                root.authMethod = detected;
            }
            if (error || root._isBiometricFailure(message)) {
                stateMsgComponent.triggerFailure(message);
            } else if (message && message.trim().length > 0) {
                stateMsgComponent.showInfo(message);
            }
        }
        function onAuthFailure(message) {
            root.handleAuthFailure(message);
        }
        function onReadyToLaunch() {
            root._resetAuthState();
            stateMsgComponent.showInfo(qsTr("Starting session…"));
            root.authFailed = false;
            const s = root._session;
            if (s?.exec) {
                if (root._user) {
                    GreeterState.saveSession(root._user.username, s.key || s.file || s.name);
                }
                Greetd.launch(s.exec.split(" ").filter(x => x.length > 0));
            }
        }
        function onError(error) {
            root.handleAuthFailure(error);
        }
    }

    // ── Main Glass Card Frame (No Borders, M3 Expressive) ──────────────
    Rectangle {
        id: panelCard
        anchors.centerIn: parent
        implicitWidth: 1344
        implicitHeight: 756
        radius: 36
        color: Qt.rgba(Colours.palette.m3surface.r,
                       Colours.palette.m3surface.g,
                       Colours.palette.m3surface.b, 0.92)
        z: sessionSplitBtn.menuOpen ? 2600 : 1

        layer.enabled: true
        layer.effect: MultiEffect {
            shadowEnabled: true
            shadowBlur: 0.8
            blurMax: 36
            shadowColor: Qt.alpha(Colours.palette.m3shadow, 0.70)
        }

        RowLayout {
            id: mainRow
            anchors.fill: parent
            anchors.margins: 24
            spacing: 36

            // ── Left Column: Weather, Fetch, Animated Logo ────────────
            ColumnLayout {
                Layout.fillWidth: true
                Layout.preferredWidth: 391
                Layout.fillHeight: true
                spacing: 14

                WeatherCard {
                    Layout.fillWidth: true
                }

                FetchCard {
                    Layout.fillWidth: true
                }

                LogoCard {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                }
            }

            // ── Center Column: Clock, Date, Avatar, User button, Password, Session ──
            ColumnLayout {
                Layout.preferredWidth: 450
                Layout.fillHeight: true
                Layout.alignment: Qt.AlignHCenter
                spacing: 4

                Item { Layout.fillHeight: true }

                LocklikeClock {
                    Layout.alignment: Qt.AlignHCenter
                    centerScale: 0.75
                }

                Text {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.topMargin: 4
                    Layout.bottomMargin: 6
                    text: root._dateStr
                    font.family: "Google Sans Flex"
                    font.pointSize: 15
                    font.weight: Font.DemiBold
                    font.variableAxes: ({ "wdth": 85, "opsz": 15 })
                    color: Colours.palette.m3onSurface
                }

                // Avatar with M3 shape mask
                Item {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.topMargin: 4
                    Layout.bottomMargin: 4
                    implicitWidth: 250
                    implicitHeight: 250

                    MaterialShape {
                        id: avatarMask
                        anchors.fill: parent
                        shape: Colours.avatarShape
                        color: Colours.palette.m3surfaceContainerHighest
                        layer.enabled: true
                    }

                    MaterialIcon {
                        anchors.centerIn: parent
                        visible: pfpImg.status !== Image.Ready
                        text: "person"
                        iconSize: 84
                        color: Colours.palette.m3onSurfaceVariant
                    }

                    Image {
                        id: pfpImg
                        anchors.fill: parent
                        source: root._user?.avatar || ""
                        fillMode: Image.PreserveAspectCrop
                        visible: status === Image.Ready
                        mipmap: true
                        smooth: true

                        layer.enabled: true
                        layer.effect: MultiEffect {
                            maskEnabled: true
                            maskSource: avatarMask
                            maskSpreadAtMin: 1
                            maskThresholdMin: 0.5
                        }
                    }

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: userModal.isOpen = !userModal.isOpen
                    }
                }

                // User switch button chip
                Rectangle {
                    id: userChip
                    Layout.alignment: Qt.AlignHCenter
                    Layout.topMargin: 2
                    Layout.bottomMargin: 6
                    implicitWidth: userRow.implicitWidth + 24
                    implicitHeight: 32
                    radius: 16
                    color: userChipMouse.containsMouse || userModal.isOpen
                        ? Colours.tPalette.m3primaryContainer
                        : Colours.tPalette.m3surfaceContainerHigh

                    Behavior on color { ColorAnimation { duration: 120 } }

                    MouseArea {
                        id: userChipMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: userModal.isOpen = !userModal.isOpen
                    }

                    RowLayout {
                        id: userRow
                        anchors.centerIn: parent
                        spacing: 6

                        MaterialIcon {
                            text: "person"
                            iconSize: 14
                            color: Colours.palette.m3primary
                        }

                        Text {
                            text: root._user ? (root._user.realName || root._user.username) : "User"
                            font.family: "Google Sans Flex"
                            font.pointSize: 11
                            font.weight: Font.DemiBold
                            color: Colours.palette.m3onSurface
                        }

                        MaterialIcon {
                            text: "swap_horiz"
                            iconSize: 14
                            color: Colours.palette.m3outline
                        }
                    }
                }

                // Password input pill
                PasswordInput {
                    id: pwInput
                    Layout.alignment: Qt.AlignHCenter
                    buffer: root.passwordBuffer
                    authenticating: root.testSimulating
                                 || (Greetd.state === GreetdState.Authenticating && !root.waitingForPassword)
                                 || Greetd.state === GreetdState.Launching
                    authFailed: root.authFailed
                    authMethod: root.authMethod
                    allowEmptySubmit: Greetd.hasBiometrics
                    hasFaceAuth: Greetd.hasFaceAuth
                    hasFingerprint: Greetd.hasFingerprint
                    authPrompt: {
                        if (root.waitingForPassword)
                            return "";
                        if (Greetd.hasFaceAuth && Greetd.hasFingerprint)
                            return qsTr("Password or Enter for bio");
                        if (Greetd.hasFaceAuth)
                            return qsTr("Password or Enter for face");
                        if (Greetd.hasFingerprint)
                            return qsTr("Password or Enter for fingerprint");
                        return "";
                    }
                    centerWidth: 420
                    onSubmitted: root._submit()
                }

                // Split button session selector row
                SessionSplitButton {
                    id: sessionSplitBtn
                    Layout.alignment: Qt.AlignHCenter
                    Layout.topMargin: 6
                    currentIndex: root.currentSessionIndex
                    onSessionChanged: idx => {
                        root.currentSessionIndex = idx;
                        const s = root._sessionsList[idx];
                        if (s && root._user) {
                            GreeterState.saveSession(root._user.username, s.key || s.file || s.name);
                        }
                    }
                }

                // State / Feedback Message
                StateMessage {
                    id: stateMsgComponent
                    Layout.alignment: Qt.AlignHCenter
                    Layout.fillWidth: true
                    Layout.topMargin: 2
                }

                Item { Layout.fillHeight: true }
            }

            // ── Right Column: Resources & Quick Actions Hub ───────────
            ColumnLayout {
                Layout.fillWidth: true
                Layout.preferredWidth: 391
                Layout.fillHeight: true
                spacing: 14

                ResourcesCard {
                    Layout.fillWidth: true
                }

                QuickActionsCard {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                }
            }
        }
    }

    // ── Session Menu Backdrop ─────────────────────────────────────────
    MouseArea {
        anchors.fill: parent
        visible: sessionSplitBtn.menuOpen
        z: 2500
        onClicked: sessionSplitBtn.menuOpen = false
    }

    // ── User Picker Modal Backdrop & Popup ────────────────────────────
    MouseArea {
        anchors.fill: parent
        visible: userModal.isOpen
        z: 3999
        onClicked: userModal.isOpen = false
    }

    UserPickerModal {
        id: userModal
        anchors.centerIn: parent
        selectedIndex: root.currentUserIndex
        z: 4000
        onUserSelected: idx => {
            root.currentUserIndex = idx;
            const user = root._usersList[idx];
            if (user) {
                GreeterState.lastUser = user.username;
                const sessIdx = SessionDiscovery.sessionIndexForUser(user.username);
                root.currentSessionIndex = sessIdx;
                const sess = root._sessionsList[sessIdx];
                if (sess) {
                    GreeterState.saveSession(user.username, sess.key || sess.file || sess.name);
                }
            }
            root.passwordBuffer = "";
            root._resetAuthState();
            root.stateMsg = "";
            root.authFailed = false;
            root._cancelSimulation();
        }
    }
}
