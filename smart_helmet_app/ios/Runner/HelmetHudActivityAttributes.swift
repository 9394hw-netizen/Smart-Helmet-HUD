import Foundation
#if canImport(ActivityKit)
import ActivityKit

/// 智慧安全帽 HUD V4 iOS Live Activities 資料模型（供主 App 與 HelmetHudWidget Extension 共用）
@available(iOS 16.2, *)
public struct HelmetHudActivityAttributes: ActivityAttributes {
  public struct ContentState: Codable, Hashable {
    public var speedText: String
    public var bleStatus: String
    public var navInstruction: String
    public var turnDistance: String
    public var alarmState: String
    public var isNavigating: Bool

    public init(
      speedText: String,
      bleStatus: String,
      navInstruction: String,
      turnDistance: String,
      alarmState: String,
      isNavigating: Bool
    ) {
      self.speedText = speedText
      self.bleStatus = bleStatus
      self.navInstruction = navInstruction
      self.turnDistance = turnDistance
      self.alarmState = alarmState
      self.isNavigating = isNavigating
    }
  }

  public var sessionTitle: String

  public init(sessionTitle: String) {
    self.sessionTitle = sessionTitle
  }
}
#endif
