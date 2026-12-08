import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

BarWidget {
  id: root
  moduleName: "vigilant-octo-triage.widget"
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  readonly property string agentDir: Quickshell.env("PR_AGENT_DIR") || (Quickshell.env("HOME") + "/pr-agent")
  property var status: null
  property bool popupOpen: false
  property bool agentRunning: false
  function close() { popupOpen = false }

  readonly property var stats: status && status.stats ? status.stats : ({})
  readonly property var usage: status && status.usage ? status.usage : ({})
  readonly property var attention: status && Array.isArray(status.attention) ? status.attention : []
  readonly property int attentionCount: attention.length
  readonly property bool overBudget: Number(usage.percent || 0) >= Number(usage.warnAt || 80)
  readonly property bool hasError: !!(status && status.lastError)
  readonly property bool alerting: Number(stats.failingCI || 0) > 0 || overBudget || hasError

  readonly property color textColor: Commons.Color.popups.text
  readonly property color dimColor: Qt.alpha(textColor, 0.6)
  readonly property color urgentColor: root.bar ? root.bar.urgent : Commons.Color.urgent

  Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  function money(v, decimals) {
    return "$" + Commons.I18n.formatNumber(Number(v || 0), decimals === undefined ? 2 : decimals)
  }
  function when(iso) {
    if (!iso) return "–"
    var d = new Date(iso)
    if (isNaN(d.getTime())) return "–"
    return d.toLocaleString(Qt.locale(Commons.I18n.formatLocale), "ddd HH:mm")
  }
  function safeUrl(u) {
    return typeof u === "string" && /^https:\/\/github\.com\/[\w.-]+\/[\w.-]+\/pull\/\d+$/.test(u)
  }

  FileView {
    id: statusFile
    path: root.agentDir + "/status.json"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      try { root.status = JSON.parse(text()) } catch (e) { root.status = null }
      root.agentRunning = false
    }
    onLoadFailed: root.status = null
  }

  // Clears the "running" state if status.json never changes (e.g. agent failed early).
  Timer {
    id: runningTimeout
    interval: 180000
    running: root.agentRunning
    onTriggered: root.agentRunning = false
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    active: root.alerting
    text: !root.status ? "󰓂"
          : root.attentionCount > 0 ? "󰓂 " + Commons.I18n.formatNumber(root.attentionCount, 0)
          : "󰓂 " + Commons.I18n.formatNumber(Number(root.stats.openPRs || 0), 0)
    tooltipText: !root.status ? strings.t("noData")
                 : strings.t("tooltip").arg(Commons.I18n.formatNumber(Number(root.stats.openPRs || 0), 0))
                                       .arg(Commons.I18n.formatNumber(root.attentionCount, 0))
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.MiddleButton) root.runAgent()
      else root.popupOpen = !root.popupOpen
    }
  }

  function runAgent() {
    if (agentRunning) return
    agentRunning = true
    root.bar.run("systemctl --user start --no-block pr-agent.service")
  }

  PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Style.space(400))
    contentHeight: popup.fittedContentHeight(column.implicitHeight)

    Column {
      id: column
      width: parent.width
      spacing: Style.space(12)

      // Header
      Column {
        width: parent.width
        spacing: Style.space(2)
        PlainLabel {
          text: strings.t("title")
          font.pixelSize: Style.font.title
          font.bold: true
        }
        PlainLabel {
          width: parent.width
          elide: Text.ElideRight
          color: root.dimColor
          font.pixelSize: Style.font.caption
          text: strings.t("checked").arg(root.when(root.status ? root.status.lastCheck : "")).arg(root.when(root.status ? root.status.nextRun : ""))
        }
      }

      PlainLabel {
        visible: !root.status
        width: parent.width
        wrapMode: Text.Wrap
        color: root.dimColor
        text: strings.t("noData")
      }

      PlainLabel {
        visible: !!(root.status && root.status.headline)
        width: parent.width
        wrapMode: Text.Wrap
        font.pixelSize: Style.font.bodySmall
        text: root.status ? String(root.status.headline || "").slice(0, 200) : ""
      }

      // Stat tiles
      Row {
        visible: !!root.status
        width: parent.width
        spacing: Style.space(6)
        Repeater {
          model: [
            { key: "stat.open",      value: root.stats.openPRs,     alert: false },
            { key: "stat.bots",      value: root.stats.botPRs,      alert: false },
            { key: "stat.failing",   value: root.stats.failingCI,   alert: Number(root.stats.failingCI || 0) > 0 },
            { key: "stat.conflicts", value: root.stats.conflicting, alert: Number(root.stats.conflicting || 0) > 0 },
            { key: "stat.stale",     value: root.stats.stale14d,    alert: false }
          ]
          delegate: Rectangle {
            required property var modelData
            width: (column.width - Style.space(6) * 4) / 5
            height: Style.space(52)
            radius: Style.cornerRadius
            color: Qt.alpha(root.textColor, 0.06)
            Column {
              anchors.centerIn: parent
              spacing: Style.space(2)
              PlainLabel {
                anchors.horizontalCenter: parent.horizontalCenter
                text: Commons.I18n.formatNumber(Number(modelData.value || 0), 0)
                color: modelData.alert ? root.urgentColor : root.textColor
                font.pixelSize: Style.font.heading
                font.bold: true
              }
              PlainLabel {
                anchors.horizontalCenter: parent.horizontalCenter
                text: strings.t(modelData.key)
                color: root.dimColor
                font.pixelSize: Style.font.caption
              }
            }
          }
        }
      }

      // Needs attention
      Column {
        visible: !!root.status
        width: parent.width
        spacing: Style.space(4)
        PlainLabel {
          text: strings.t("attention").toUpperCase()
          color: root.dimColor
          font.pixelSize: Style.font.caption
          font.letterSpacing: 1
        }
        PlainLabel {
          visible: root.attentionCount === 0
          color: root.dimColor
          font.pixelSize: Style.font.bodySmall
          text: strings.t("allClear")
        }
        Repeater {
          model: root.attention
          delegate: Rectangle {
            required property var modelData
            width: column.width
            height: rowCol.implicitHeight + Style.space(8)
            radius: Style.cornerRadius
            color: rowHover.hovered && root.safeUrl(modelData.url) ? Qt.alpha(root.textColor, 0.08) : "transparent"
            Column {
              id: rowCol
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              anchors.leftMargin: Style.space(4)
              anchors.rightMargin: Style.space(4)
              spacing: Style.space(1)
              Row {
                width: parent.width
                spacing: Style.space(8)
                PlainLabel {
                  id: refLabel
                  text: String(modelData.repo || "").slice(0, 60) + "#" + Number(modelData.number || 0)
                  font.bold: true
                  font.pixelSize: Style.font.bodySmall
                }
                PlainLabel {
                  text: strings.t(modelData.why === "CI failing" ? "why.ci"
                                  : modelData.why === "Merge conflict" ? "why.conflict" : "why.changes")
                  color: modelData.why === "CI failing" ? root.urgentColor : root.dimColor
                  font.pixelSize: Style.font.caption
                  anchors.baseline: refLabel.baseline
                }
                PlainLabel {
                  text: strings.tn("daysAgo", Number(modelData.days || 0)).arg(Commons.I18n.formatNumber(Number(modelData.days || 0), 0))
                  color: root.dimColor
                  font.pixelSize: Style.font.caption
                  anchors.baseline: refLabel.baseline
                }
              }
              PlainLabel {
                width: parent.width
                elide: Text.ElideRight
                color: root.dimColor
                font.pixelSize: Style.font.caption
                text: String(modelData.title || "")
              }
            }
            HoverHandler { id: rowHover; cursorShape: root.safeUrl(modelData.url) ? Qt.PointingHandCursor : Qt.ArrowCursor }
            TapHandler {
              onTapped: if (root.safeUrl(modelData.url)) { Qt.openUrlExternally(modelData.url); root.close() }
            }
          }
        }
      }

      Rectangle { width: parent.width; height: Style.spacing.hairline; color: root.textColor; opacity: 0.12 }

      // Usage
      Column {
        visible: !!root.status
        width: parent.width
        spacing: Style.space(6)
        PlainLabel {
          text: strings.t("usage").toUpperCase()
          color: root.dimColor
          font.pixelSize: Style.font.caption
          font.letterSpacing: 1
        }
        Row {
          spacing: Style.space(6)
          PlainLabel {
            id: mtdLabel
            text: root.money(root.usage.monthCost)
            font.pixelSize: Style.font.display
            font.bold: true
            color: root.overBudget ? root.urgentColor : root.textColor
          }
          PlainLabel {
            anchors.baseline: mtdLabel.baseline
            color: root.dimColor
            font.pixelSize: Style.font.bodySmall
            text: strings.t("ofBudget").arg(root.money(root.usage.budget)).arg(Commons.I18n.formatNumber(Number(root.usage.percent || 0), 0))
          }
        }
        Rectangle {
          width: parent.width
          height: Style.space(6)
          radius: height / 2
          color: Qt.alpha(root.textColor, 0.1)
          Rectangle {
            height: parent.height
            radius: parent.radius
            width: parent.width * Math.min(1, Math.max(0, Number(root.usage.percent || 0) / 100))
            color: root.overBudget ? root.urgentColor : Commons.Color.accent
          }
        }
        PlainLabel {
          width: parent.width
          wrapMode: Text.Wrap
          color: root.dimColor
          font.pixelSize: Style.font.caption
          text: strings.tn("calls", Number(root.usage.monthCalls || 0))
                  .arg(Commons.I18n.formatNumber(Number(root.usage.monthCalls || 0), 0))
                  .arg(Commons.I18n.formatNumber(Number(root.usage.monthRuns || 0), 0))
                + "  ·  " + strings.t("allTime").arg(root.money(root.usage.allTimeCost))
        }
        PlainLabel {
          visible: !!root.usage.lastCall
          width: parent.width
          elide: Text.ElideRight
          color: root.dimColor
          font.pixelSize: Style.font.caption
          text: root.usage.lastCall
                ? strings.t("lastCall").arg(root.when(root.usage.lastCall.ts))
                    .arg(root.money(root.usage.lastCall.cost_usd, 4))
                    .arg(String(root.usage.lastCall.model || "").replace(/^claude-/, "").slice(0, 40))
                : ""
        }
      }

      PlainLabel {
        visible: root.hasError
        width: parent.width
        wrapMode: Text.Wrap
        color: root.urgentColor
        font.pixelSize: Style.font.bodySmall
        text: root.status ? strings.t("error").arg(String(root.status.lastError || "").slice(0, 160)) : ""
      }

      // Actions
      Row {
        spacing: Style.space(16)
        PlainLabel {
          text: (root.agentRunning ? "󰑐 " + strings.t("running") : "󰑐 " + strings.t("runNow"))
          color: root.agentRunning ? root.dimColor : root.textColor
          font.pixelSize: Style.font.bodySmall
          HoverHandler { cursorShape: Qt.PointingHandCursor }
          TapHandler { onTapped: root.runAgent() }
        }
        PlainLabel {
          visible: !!(root.status && root.status.reportPath)
          text: "󰧮 " + strings.t("openReport")
          font.pixelSize: Style.font.bodySmall
          HoverHandler { cursorShape: Qt.PointingHandCursor }
          TapHandler {
            onTapped: {
              Qt.openUrlExternally("file://" + root.status.reportPath)
              root.close()
            }
          }
        }
      }
    }
  }
}
