import QtQuick
import qs.Commons
import qs.Ui
import "Model.js" as Model

ExpandableSection {
  id: root

  required property var profiles
  required property string activeProfileId
  required property var anchorOptions
  required property string anchorDisplayName
  required property var match
  required property var displays
  required property var workspaceAssignments
  property bool busy: false
  property bool confirmationPending: false
  property string expandedPreviewId: ""

  signal selectRequested(string profileId)
  signal previewRequested(string profileId)
  signal renameRequested(string profileId, string name)
  signal duplicateRequested(string profileId, string name)
  signal deleteRequested(string profileId)
  signal movedKeepRequested(string choice, string profileId)
  signal anchorRequested(string name)

  function previewStatus(profile) {
    return (profile && profile.previewStatus) || ({})
  }

  function previewCompatible(profile) {
    var status = previewStatus(profile)
    return String(status.status || "") === "exact"
      && status.legacyConnectorOnly !== true
  }

  function previewDisabledReason(profile) {
    var status = previewStatus(profile)
    if (status.legacyConnectorOnly === true)
      return "Re-save this profile from the current displays to add identity evidence"
    var value = String(status.status || "new")
    if (value === "moved")
      return "This profile's displays moved connectors; preview needs an exact match"
    if (value === "weak")
      return "Identity evidence is weak; use Identify before previewing"
    if (value === "ambiguous")
      return "Identical displays cannot be assigned safely; use Identify"
    if (value !== "exact")
      return "This profile is for a different connected display set"
    return "Preview saved layout"
  }

  function summaryFor(profile) {
    return Model.profileChangeSummary(profile, root.displays, root.workspaceAssignments)
  }

  title: "PROFILES"
  summary: String((match || {}).status || "new").toUpperCase()

  onProfilesChanged: {
    var stillPresent = false
    for (var i = 0; i < root.profiles.length; i++) {
      if (String((root.profiles[i] || {}).id || "") === root.expandedPreviewId) {
        stillPresent = true
        break
      }
    }
    if (!stillPresent) root.expandedPreviewId = ""
  }

  Text {
    width: parent.width
    text: {
      var status = String((root.match || {}).status || "new")
      if (status === "exact") return "This display set exactly matches a saved profile."
      if (status === "moved") return "A known display moved connectors. Review its modes before keeping."
      if (status === "weak") return "The match is uncertain. Identify the displays before keeping."
      if (status === "ambiguous") return "Identical displays cannot be assigned safely yet."
      return "This is a new display set. Existing profiles will not be changed."
    }
    textFormat: Text.PlainText
    color: Qt.darker(root.foreground, 1.35)
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
    wrapMode: Text.Wrap
  }

  Text {
    width: parent.width
    visible: root.profiles.length === 0
    text: "Keep a display layout to create your first profile."
    textFormat: Text.PlainText
    color: Qt.darker(root.foreground, 1.35)
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
    wrapMode: Text.Wrap
  }

  PanelSectionHeader {
    width: parent.width
    text: "ANCHOR DISPLAY"
    foreground: root.foreground
    fontFamily: root.fontFamily
  }

  Dropdown {
    width: parent.width
    showLabel: false
    options: root.anchorOptions
    value: root.anchorDisplayName
    enabled: !root.busy && !root.confirmationPending && root.anchorOptions.length > 0
    foreground: root.foreground
    fontFamily: root.fontFamily
    onChanged: function(value) { root.anchorRequested(String(value)) }
  }

  Text {
    width: parent.width
    text: "Saved positions are measured from this display, so screens may have negative coordinates."
    textFormat: Text.PlainText
    color: Qt.darker(root.foreground, 1.35)
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
    wrapMode: Text.Wrap
  }

  Repeater {
    model: root.profiles

    BorderSurface {
      id: profileCard
      required property var modelData
      readonly property var previewSummary: root.summaryFor(modelData)
      readonly property bool compatible: root.previewCompatible(modelData)
      readonly property bool previewing: root.expandedPreviewId === modelData.id
      width: parent.width
      implicitHeight: content.implicitHeight + Style.spacing.controlPaddingY * 2
      color: modelData.id === root.activeProfileId
        ? Style.selectedFillFor(root.foreground, Color.accent)
        : Style.normalFillFor(root.foreground)
      borderSpec: Border.controlSpec(modelData.id === root.activeProfileId ? "selected" : "normal",
                                     root.foreground, Color.accent)
      radius: Style.cornerRadius

      Column {
        id: content
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: Style.spacing.controlPaddingX
        spacing: Style.spacing.xs

        Row {
          id: profileRow
          width: parent.width
          spacing: Style.spacing.xs

          TextField {
            width: Math.max(Style.space(120), parent.width - actions.implicitWidth - parent.spacing)
            text: String(modelData.name || "")
            enabled: !root.busy
            foreground: root.foreground
            onAccepted: if (text !== modelData.name) root.renameRequested(modelData.id, text)
          }

          Row {
            id: actions
            spacing: Style.spacing.xs

            PanelActionButton {
              iconText: "󰍹"
              tooltipText: profileCard.compatible
                ? "Preview saved layout" : root.previewDisabledReason(modelData)
              focusable: true
              enabled: !root.busy && !root.confirmationPending && profileCard.compatible
              foreground: root.foreground
              onClicked: {
                root.expandedPreviewId = profileCard.previewing
                  ? "" : String(modelData.id || "")
              }
            }
            PanelActionButton {
              iconText: "󰄬"
              tooltipText: "Select profile"
              focusable: true
              enabled: !root.busy && modelData.id !== root.activeProfileId
              foreground: root.foreground
              onClicked: root.selectRequested(modelData.id)
            }
            PanelActionButton {
              iconText: "󰆏"
              tooltipText: "Duplicate profile"
              focusable: true
              enabled: !root.busy
              foreground: root.foreground
              onClicked: root.duplicateRequested(modelData.id, modelData.name + " Copy")
            }
            PanelActionButton {
              iconText: "󰆴"
              tooltipText: "Delete profile"
              focusable: true
              enabled: !root.busy
              foreground: root.foreground
              hoverColor: Color.urgent
              onClicked: root.deleteRequested(modelData.id)
            }
          }
        }

        Column {
          id: previewDetails
          width: parent.width
          visible: profileCard.previewing
          spacing: Style.spacing.xs

          Text {
            width: parent.width
            text: profileCard.previewSummary.changed
              ? "WILL CHANGE"
              : "NO DISPLAY CHANGES"
            textFormat: Text.PlainText
            color: Qt.darker(root.foreground, 1.2)
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: true
          }

          Text {
            width: parent.width
            visible: !profileCard.previewSummary.changed
            text: "This profile already matches the live displays and workspace targets."
            textFormat: Text.PlainText
            color: Qt.darker(root.foreground, 1.35)
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.Wrap
          }

          Repeater {
            model: profileCard.previewSummary.changes

            Text {
              required property var modelData
              width: previewDetails.width
              text: String(modelData.label || modelData.name || "")
                + ": " + (modelData.changes || []).join(" · ")
              textFormat: Text.PlainText
              color: Qt.darker(root.foreground, 1.35)
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.Wrap
            }
          }

          Repeater {
            model: profileCard.previewSummary.workspaceChanges

            Text {
              required property var modelData
              width: previewDetails.width
              text: "Workspace " + (Number(modelData.workspace) === 10
                  ? "0" : String(modelData.workspace))
                + ": " + (String(modelData.from || "") || "unassigned")
                + " → " + (String(modelData.to || "") || "unassigned")
              textFormat: Text.PlainText
              color: Qt.darker(root.foreground, 1.35)
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.Wrap
            }
          }

          Row {
            width: parent.width
            spacing: Style.spacing.xs
            readonly property real cellWidth: (width - spacing) / 2

            Button {
              width: parent.cellWidth
              text: profileCard.previewSummary.changed
                ? "Preview on screen" : "Use this profile"
              focusable: true
              bordered: true
              enabled: !root.busy && !root.confirmationPending
              foreground: root.foreground
              fontFamily: root.fontFamily
              onClicked: root.previewRequested(modelData.id)
            }
            Button {
              width: parent.cellWidth
              text: "Cancel"
              focusable: true
              bordered: true
              enabled: !root.busy
              foreground: root.foreground
              fontFamily: root.fontFamily
              onClicked: root.expandedPreviewId = ""
            }
          }
        }
      }
    }
  }

  Row {
    width: parent.width
    visible: root.confirmationPending && String((root.match || {}).status) === "moved"
    spacing: Style.spacing.xs
    readonly property real cellWidth: (width - spacing) / 2

    Button {
      width: parent.cellWidth
      text: "Update profile"
      focusable: true
      bordered: true
      enabled: !root.busy
      foreground: root.foreground
      fontFamily: root.fontFamily
      onClicked: root.movedKeepRequested("update-profile", root.match.profileId)
    }
    Button {
      width: parent.cellWidth
      text: "Save as new"
      focusable: true
      bordered: true
      enabled: !root.busy
      foreground: root.foreground
      fontFamily: root.fontFamily
      onClicked: root.movedKeepRequested("fork-profile", root.match.profileId)
    }
  }
}
