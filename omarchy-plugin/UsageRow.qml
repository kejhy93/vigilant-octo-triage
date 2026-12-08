import QtQuick
import qs.Commons
import qs.Commons as Commons

// One usage line: title, month-to-date spend against its own budget, progress bar, detail text.
Column {
  id: row
  property string title: ""
  property var usage: ({})
  property string detail: ""
  property string budgetText: ""
  property color textColor: Commons.Color.popups.text
  property color dimColor: Qt.alpha(textColor, 0.6)
  property color urgentColor: Commons.Color.urgent
  readonly property real percent: Number(usage && usage.percent || 0)
  readonly property bool over: percent >= Number(usage && usage.warnAt || 80)

  spacing: Style.space(3)

  Row {
    width: parent.width
    spacing: Style.space(6)
    PlainLabel {
      id: titleLabel
      width: Style.space(64)
      text: row.title
      font.pixelSize: Style.font.bodySmall
      font.bold: true
      color: row.textColor
    }
    PlainLabel {
      id: amount
      text: "$" + Commons.I18n.formatNumber(Number(row.usage && row.usage.monthCost || 0), 2)
      font.pixelSize: Style.font.heading
      font.bold: true
      color: row.over ? row.urgentColor : row.textColor
      anchors.baseline: titleLabel.baseline
    }
    PlainLabel {
      anchors.baseline: titleLabel.baseline
      text: row.budgetText
      color: row.dimColor
      font.pixelSize: Style.font.caption
    }
  }
  Rectangle {
    width: parent.width
    height: Style.space(5)
    radius: height / 2
    color: Qt.alpha(row.textColor, 0.1)
    Rectangle {
      height: parent.height
      radius: parent.radius
      width: parent.width * Math.min(1, Math.max(0, row.percent / 100))
      color: row.over ? row.urgentColor : Commons.Color.accent
    }
  }
  PlainLabel {
    visible: row.detail !== ""
    width: parent.width
    elide: Text.ElideRight
    text: row.detail
    color: row.dimColor
    font.pixelSize: Style.font.caption
  }
}
