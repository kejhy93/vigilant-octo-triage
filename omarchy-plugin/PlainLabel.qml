import QtQuick
import qs.Commons
import qs.Commons as Commons

// All plugin text is plain: status.json carries PR titles from GitHub.
Text {
  textFormat: Text.PlainText
  color: Commons.Color.popups.text
  font.family: Style.font.family
  font.pixelSize: Style.font.body
}
