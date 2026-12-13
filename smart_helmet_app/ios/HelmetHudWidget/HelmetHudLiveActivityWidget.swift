import ActivityKit
import SwiftUI
import WidgetKit

@available(iOS 16.2, *)
struct HelmetHudLiveActivityWidget: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: HelmetHudActivityAttributes.self) { context in
      // 鎖定畫面 / 通知中心即時動態卡片
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          Image(systemName: "shield.lefthalf.filled")
            .foregroundColor(.cyan)
          Text(context.attributes.sessionTitle)
            .font(.caption.bold())
            .foregroundColor(.white.opacity(0.85))
          Spacer()
          Text(context.state.bleStatus)
            .font(.caption2.bold())
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.cyan.opacity(0.2))
            .foregroundColor(.cyan)
            .clipShape(Capsule())
        }

        HStack(alignment: .firstTextBaseline, spacing: 12) {
          HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(context.isStale ? "--" : context.state.speedText)
              .font(.system(size: 32, weight: .black, design: .rounded))
              .foregroundColor(.white)
              .monospacedDigit()
            Text("km/h")
              .font(.caption2.bold())
              .foregroundColor(.cyan)
          }

          Divider()
            .frame(height: 28)
            .background(Color.white.opacity(0.25))

          VStack(alignment: .leading, spacing: 2) {
            if context.isStale {
              Text("導航暫停・等待定位更新")
                .font(.subheadline.bold())
                .foregroundColor(.orange)
                .lineLimit(1)
            } else if context.state.isNavigating && !context.state.navInstruction.isEmpty {
              Text("\(context.state.navInstruction) \(context.state.turnDistance)")
                .font(.subheadline.bold())
                .foregroundColor(.green)
                .lineLimit(1)
            } else {
              Text(context.state.alarmState)
                .font(.subheadline.bold())
                .foregroundColor(
                  context.state.alarmState.contains("警報") || context.state.alarmState.contains("倒數")
                    ? .red
                    : .green
                )
                .lineLimit(1)
            }
            Text("安全帽獨立監控中")
              .font(.caption2)
              .foregroundColor(.white.opacity(0.65))
          }
          Spacer()
        }
      }
      .padding(14)
      .activityBackgroundTint(Color(red: 0.05, green: 0.09, blue: 0.16))
      .activitySystemActionForegroundColor(.cyan)
    } dynamicIsland: { context in
      DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          VStack(alignment: .leading, spacing: 2) {
            Text(context.isStale ? "--" : context.state.speedText)
              .font(.title2.bold())
              .foregroundColor(.white)
              .monospacedDigit()
            Text("km/h")
              .font(.caption2)
              .foregroundColor(.cyan)
          }
        }
        DynamicIslandExpandedRegion(.trailing) {
          VStack(alignment: .trailing, spacing: 2) {
            Text(context.state.bleStatus)
              .font(.caption.bold())
              .foregroundColor(.cyan)
            Text(context.state.alarmState)
              .font(.caption2)
              .foregroundColor(
                context.state.alarmState.contains("警報") || context.state.alarmState.contains("倒數")
                  ? .red
                  : .green
              )
          }
        }
        DynamicIslandExpandedRegion(.bottom) {
          HStack {
            Image(systemName: !context.isStale && context.state.isNavigating ? "arrow.turn.up.right" : "shield.checkerboard")
              .foregroundColor(.cyan)
            Text(
              context.isStale
                ? "導航暫停・資料逾時"
                : "\(context.state.navInstruction) \(context.state.turnDistance)"
            )
            .font(.caption.bold())
            .foregroundColor(.white)
            .lineLimit(1)
            Spacer()
          }
        }
      } compactLeading: {
        Text(context.isStale ? "--" : "\(context.state.speedText)k")
          .font(.caption2.bold())
          .foregroundColor(.cyan)
          .monospacedDigit()
      } compactTrailing: {
        Text(
          context.isStale
            ? "暫停"
            : (context.state.turnDistance.isEmpty
                ? (context.state.navInstruction.isEmpty ? "導航" : context.state.navInstruction)
                : context.state.turnDistance)
        )
          .font(.caption2.bold())
          .foregroundColor(context.isStale ? .orange : .green)
          .lineLimit(1)
      } minimal: {
        Image(systemName: "shield.fill")
          .foregroundColor(.cyan)
      }
    }
  }
}

@main
@available(iOS 16.2, *)
struct HelmetHudWidgetBundle: WidgetBundle {
  var body: some Widget {
    HelmetHudLiveActivityWidget()
  }
}
