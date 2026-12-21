// SPDX-License-Identifier: GPL-3.0-or-later
#include "src/platform/linux/input/ds5_controls.h"

int main() {
  using namespace dualsense_controls;
  platf::gamepad::ds5_controls_tracker tracker;
  inputtino::PS5Joypad::Controls all;
  all.player_leds = 0x15;
  all.led_brightness = 1;
  all.mute_led = 2;
  all.speaker_volume = 0x4B;
  all.headphone_volume = 0xFF;

  auto out = tracker.update(all);
  if (out.valid_mask != out_all_mask || out.player_leds != 0x15 || out.led_brightness != 1 || out.mic_led != 2 ||
      out.speaker_volume != 0x4B || out.headphone_volume != 0x7F) return 1;
  if (!encode_output(session_feature, 3, out)) return 2;  // clamped values are valid on the wire
  if (tracker.update(all).valid_mask != 0) return 3;  // repeats are dropped

  inputtino::PS5Joypad::Controls mute;
  mute.mute_led = 0;
  if (out = tracker.update(mute); out.valid_mask != out_mic_led || out.mic_led != 0) return 4;

  // A first report of zero is a change: the client does not know the value yet.
  platf::gamepad::ds5_controls_tracker fresh;
  if (fresh.update(mute).valid_mask != out_mic_led) return 5;
  return 0;
}
