// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include <algorithm>
#include <cstdint>
#include <inputtino/input.hpp>

#include "src/dualsense_controls_protocol.h"

namespace platf::gamepad {
  /**
   * @brief Turns the LED and volume fields of output reports into 0x5506 updates.
   * @details Games and hid-playstation repeat the same values in many reports. Only changes are returned.
   */
  class ds5_controls_tracker {
  public:
    /// @return The changed fields. `valid_mask` is 0 when nothing changed.
    dualsense_controls::output_payload update(const inputtino::PS5Joypad::Controls &controls) {
      using namespace dualsense_controls;
      std::uint16_t changed = 0;
      const auto track = [&](const std::optional<std::uint8_t> &value, std::uint8_t max, std::uint16_t bit, std::uint8_t &current) {
        if (!value) return;
        const auto clamped = std::min(*value, max);
        if ((state_.valid_mask & bit) && current == clamped) return;
        current = clamped;
        state_.valid_mask |= bit;
        changed |= bit;
      };
      track(controls.player_leds, 0x1F, out_player_leds, state_.player_leds);
      track(controls.led_brightness, 2, out_led_brightness, state_.led_brightness);
      track(controls.mute_led, 2, out_mic_led, state_.mic_led);
      track(controls.speaker_volume, 0xFF, out_speaker_volume, state_.speaker_volume);
      track(controls.headphone_volume, 0x7F, out_headphone_volume, state_.headphone_volume);
      auto result = state_;
      result.valid_mask = changed;
      return result;
    }

  private:
    dualsense_controls::output_payload state_ {};  // valid_mask: fields seen so far
  };
}  // namespace platf::gamepad
