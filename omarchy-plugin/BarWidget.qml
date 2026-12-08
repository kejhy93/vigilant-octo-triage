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
  readonly property var checkUsage: usage.checks || ({})
  readonly property var reviewUsage: usage.reviews || ({})
  readonly property var reviews: status && status.reviews ? status.reviews : ({})
  readonly property var attention: status && Array.isArray(status.attention) ? status.attention : []
  readonly property int attentionCount: attention.length
  readonly property bool overBudget: Number(checkUsage.percent || 0) >= Number(checkUsage.warnAt || 80)
                                     || Number(reviewUsage.percent || 0) >= Number(reviewUsage.warnAt || 80)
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

      // Code reviews
      Column {
        visible: !!root.status && !!root.status.reviews
        width: parent.width
        spacing: Style.space(4)
        PlainLabel {
          text: strings.t("reviews").toUpperCase()
          color: root.dimColor
          font.pixelSize: Style.font.caption
          font.letterSpacing: 1
        }
        PlainLabel {
          width: parent.width
          wrapMode: Text.Wrap
          font.pixelSize: Style.font.bodySmall
          color: Number(root.reviews.awaitingThreads || 0) > 0 ? root.textColor : root.dimColor
          text: strings.tn("awaiting", Number(root.reviews.awaitingThreads || 0))
                  .arg(Commons.I18n.formatNumber(Number(root.reviews.awaitingThreads || 0), 0))
                + "  ·  " + strings.t("reviewSummary")
                  .arg(Commons.I18n.formatNumber(Number(root.reviews.reviewable || 0), 0))
                  .arg(Commons.I18n.formatNumber(Number(root.reviews.upToDate || 0), 0))
                  .arg(Commons.I18n.formatNumber(Number(root.reviews.renovateSkipped || 0), 0))
        }
        Repeater {
          model: Array.isArray(root.reviews.awaitingReply) ? root.reviews.awaitingReply : []
          delegate: Rectangle {
            required property var modelData
            width: column.width
            height: awaitRow.implicitHeight + Style.space(6)
            radius: Style.cornerRadius
            color: awaitHover.hovered && root.safeUrl(modelData.url) ? Qt.alpha(root.textColor, 0.08) : "transparent"
            Row {
              id: awaitRow
              anchors.left: parent.left
              anchors.leftMargin: Style.space(4)
              anchors.verticalCenter: parent.verticalCenter
              width: parent.width - Style.space(8)
              spacing: Style.space(8)
              PlainLabel {
                id: awaitRef
                text: String(modelData.repo || "").slice(0, 60) + "#" + Number(modelData.number || 0)
                font.bold: true
                font.pixelSize: Style.font.bodySmall
              }
              PlainLabel {
                anchors.baseline: awaitRef.baseline
                width: Math.max(0, parent.width - awaitRef.implicitWidth - Style.space(8))
                elide: Text.ElideRight
                color: root.dimColor
                font.pixelSize: Style.font.caption
                text: strings.tn("threads", Number(modelData.threads || 0)).arg(Commons.I18n.formatNumber(Number(modelData.threads || 0), 0))
                      + " · " + String(modelData.title || "")
              }
            }
            HoverHandler { id: awaitHover; cursorShape: root.safeUrl(modelData.url) ? Qt.PointingHandCursor : Qt.ArrowCursor }
            TapHandler { onTapped: if (root.safeUrl(modelData.url)) { Qt.openUrlExternally(modelData.url); root.close() } }
          }
        }
      }

      Rectangle { width: parent.width; height: Style.spacing.hairline; color: root.textColor; opacity: 0.12 }

      // Usage: PR checks and PR reviews are tracked and budgeted separately
      Column {
        visible: !!root.status
        width: parent.width
        spacing: Style.space(8)
        PlainLabel {
          text: strings.t("usage").toUpperCase()
          color: root.dimColor
          font.pixelSize: Style.font.caption
          font.letterSpacing: 1
        }
        UsageRow {
          width: parent.width
          title: strings.t("checks")
          usage: root.checkUsage
          textColor: root.textColor
          urgentColor: root.urgentColor
          budgetText: strings.t("ofBudget").arg(root.money(root.checkUsage.budget)).arg(Commons.I18n.formatNumber(Number(root.checkUsage.percent || 0), 0))
          detail: strings.tn("calls", Number(root.checkUsage.monthCalls || 0))
                    .arg(Commons.I18n.formatNumber(Number(root.checkUsage.monthCalls || 0), 0))
                    .arg(Commons.I18n.formatNumber(Number(root.checkUsage.monthRuns || 0), 0))
                  + (root.checkUsage.lastCall
                     ? "  ·  " + strings.t("last").arg(root.when(root.checkUsage.lastCall.ts)).arg(root.money(root.checkUsage.lastCall.cost_usd, 4))
                     : "")
        }
        UsageRow {
          width: parent.width
          title: strings.t("reviewsShort")
          usage: root.reviewUsage
          textColor: root.textColor
          urgentColor: root.urgentColor
          budgetText: strings.t("ofBudget").arg(root.money(root.reviewUsage.budget)).arg(Commons.I18n.formatNumber(Number(root.reviewUsage.percent || 0), 0))
          detail: strings.t("reviewCounts")
                    .arg(Commons.I18n.formatNumber(Number(root.reviewUsage.monthReviews || 0), 0))
                    .arg(Commons.I18n.formatNumber(Number(root.reviewUsage.monthFollowups || 0), 0))
                  + (root.reviewUsage.lastCall
                     ? "  ·  " + strings.t("last").arg(root.when(root.reviewUsage.lastCall.ts)).arg(root.money(root.reviewUsage.lastCall.cost_usd, 4))
                     : "")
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
