#include <cstdio>
#include "FallAlarm.h"

// 用虛擬時間逐毫秒送入合成訊號，驗證邊界當下的狀態與轉換次數。
using A = FallAlarm;
struct Step { unsigned ms; A::State state; };
const char *names[] = {"待命", "倒數", "警報", "等待復歸", "預觀察"};

template <size_t N>
bool replay(const char *title, unsigned tiltMs, bool impact, int cancelMs,
            unsigned endMs, const Step (&expected)[N]) {
  A alarm;
  size_t next = 0;
  std::printf("%s", title);
  for (unsigned t = 0; t <= endMs; ++t) {
    A::MultiConditionInput input;
    input.imuValid = true;
    input.tilted = t < tiltMs;
    input.upright = !input.tilted;
    input.stationary = true;
    input.impactDetected = impact && t == 0;
    input.pressEdge = static_cast<int>(t) == cancelMs;
    input.released = !input.pressEdge;
    const auto before = alarm.state;
    alarm.updateMulti(t + 100, input);  // 避開以零代表無事件的時間戳記。
    if (before != alarm.state) {
      std::printf(" → %u ms %s", t, names[alarm.state]);
      if (next >= N || expected[next].ms != t || expected[next].state != alarm.state)
        return false;
      ++next;
    }
  }
  std::puts("");
  return next == N;
}

int main() {
  const Step brief[] = {{600,A::PRE_TRIGGER},{900,A::ARMED}};
  const Step normal[] = {{600,A::PRE_TRIGGER},{2200,A::COUNTDOWN},{17200,A::ALARM}};
  const Step fast[] = {{600,A::PRE_TRIGGER},{1400,A::COUNTDOWN},{16400,A::ALARM}};
  const Step cancel[] = {{600,A::PRE_TRIGGER},{2200,A::COUNTDOWN},
                         {17200,A::WAIT_RECOVERY},{20201,A::ARMED}};
  return replay("短暫傾斜",900,false,-1,18000,brief) &&
         replay("持續傾斜",18001,false,-1,18000,normal) &&
         replay("合併衝擊",18001,true,-1,18000,fast) &&
         replay("到期同時取消",17201,false,17200,21000,cancel) ? 0 : 1;
}
