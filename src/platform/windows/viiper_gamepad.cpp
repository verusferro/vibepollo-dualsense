/**
 * @file src/platform/windows/viiper_gamepad.cpp
 * @brief Gamepad slots backed by the VIIPER native USB DualSense device.
 */

// standard includes
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <optional>
#include <span>

// local includes
#include "src/controller_diagnostics.h"
#include "src/logging.h"
#include "viiper_dualsense.h"
#include "viiper_gamepad.h"

using namespace std::literals;

namespace platf::viiper_gamepad {
  /**
   * @brief Runtime state for one virtual gamepad.
   */
  struct gamepad_t {
    std::unique_ptr<viiper_dualsense::device_t> device;  ///< Native USB composite DualSense backend.
    feedback_queue_t feedback_queue;  ///< Feedback queue for client output events.
    std::array<std::optional<std::uint32_t>, 2> touch_ids;  ///< Client touch IDs assigned to touchpad slots.
    std::uint8_t client_relative_index = 0;  ///< Client-relative controller index.
    std::optional<std::array<std::uint16_t, 2>> last_rumble;  ///< Last low/high-frequency rumble.
    std::optional<std::array<std::uint8_t, 3>> last_rgb;  ///< Last lightbar color.
    std::optional<std::uint8_t> last_player_leds;  ///< Last player LED mask.
  };

  namespace {

    // DualSense USB output report (report id 0x02), byte offsets.
    constexpr std::size_t report_size = 48;
    constexpr std::uint8_t report_id = 0x02;
    constexpr std::size_t valid_flag0 = 1;  // 0x01 rumble, 0x04 right trigger, 0x08 left trigger
    constexpr std::size_t valid_flag1 = 2;  // 0x04 lightbar, 0x10 player LEDs
    constexpr std::size_t motor_right = 3;
    constexpr std::size_t motor_left = 4;
    constexpr std::size_t right_trigger = 11;  // effect type, then 10 parameter bytes
    constexpr std::size_t left_trigger = 22;  // effect type, then 10 parameter bytes
    constexpr std::size_t valid_flag2 = 39;  // 0x04 compatible vibration
    constexpr std::size_t player_leds = 44;
    constexpr std::size_t lightbar = 45;  // r, g, b

    void raise_feedback(gamepad_t &gamepad, const gamepad_feedback_msg_t &message) {
      if (gamepad.feedback_queue) {
        gamepad.feedback_queue->raise(message);
      }
    }

    std::array<std::uint8_t, 10> parameters(std::span<const std::uint8_t> raw, std::size_t offset) {
      std::array<std::uint8_t, 10> result {};
      std::copy_n(raw.begin() + offset, result.size(), result.begin());
      return result;
    }

    void handle_output_report(gamepad_t &gamepad, std::span<const std::uint8_t> raw) {
      if (raw.size() < report_size || raw[0] != report_id) {
        return;
      }

      // Artemis Extended player LED transport: the five-bit mask rides the
      // adaptive-trigger feedback with the otherwise unused flag 0x80.
      if (raw[valid_flag1] & 0x10) {
        const auto leds = static_cast<std::uint8_t>(raw[player_leds] & 0x1F);
        if (gamepad.last_player_leds != leds) {
          gamepad.last_player_leds = leds;
          std::array<std::uint8_t, 10> payload {};
          payload[0] = leds;
          raise_feedback(gamepad, gamepad_feedback_msg_t::make_adaptive_triggers(
            gamepad.client_relative_index, 0x80, 0, 0, payload, std::array<std::uint8_t, 10> {}
          ));
        }
      }

      const auto flag0 = raw[valid_flag0];
      const auto flag1 = raw[valid_flag1];
      const auto flag2 = raw[valid_flag2];

      // An all-zero valid mask means "stop rumbling"; the motor bytes are ignored.
      const bool vibration = (flag0 & 0x01) || (flag2 & 0x04);
      if (vibration || (flag0 | flag1 | flag2) == 0) {
        // 0..255 -> 0..65535
        const std::array<std::uint16_t, 2> rumble {
          static_cast<std::uint16_t>(vibration ? raw[motor_left] * 257 : 0),
          static_cast<std::uint16_t>(vibration ? raw[motor_right] * 257 : 0),
        };
        if (gamepad.last_rumble != rumble) {
          gamepad.last_rumble = rumble;
          raise_feedback(gamepad, gamepad_feedback_msg_t::make_rumble(gamepad.client_relative_index, rumble[0], rumble[1]));
        }
      }

      if (flag1 & 0x04) {
        const std::array<std::uint8_t, 3> rgb {raw[lightbar], raw[lightbar + 1], raw[lightbar + 2]};
        if (gamepad.last_rgb != rgb) {
          gamepad.last_rgb = rgb;
          raise_feedback(gamepad, gamepad_feedback_msg_t::make_rgb_led(gamepad.client_relative_index, rgb[0], rgb[1], rgb[2]));
        }
      }

      if (const auto triggers = static_cast<std::uint8_t>(flag0 & 0x0C)) {
        raise_feedback(gamepad, gamepad_feedback_msg_t::make_adaptive_triggers(
          gamepad.client_relative_index, triggers, raw[left_trigger], raw[right_trigger],
          parameters(raw, left_trigger + 1), parameters(raw, right_trigger + 1)
        ));
      }
    }

    std::uint32_t viiper_buttons(const gamepad_state_t &state) {
      const auto flags = state.buttonFlags;
      std::uint32_t result = 0;
      if (flags & X) result |= 0x00000010;
      if (flags & A) result |= 0x00000020;
      if (flags & B) result |= 0x00000040;
      if (flags & Y) result |= 0x00000080;
      if (flags & LEFT_BUTTON) result |= 0x00000100;
      if (flags & RIGHT_BUTTON) result |= 0x00000200;
      if (state.lt != 0) result |= 0x00000400;
      if (state.rt != 0) result |= 0x00000800;
      if (flags & BACK) result |= 0x00001000;
      if (flags & START) result |= 0x00002000;
      if (flags & LEFT_STICK) result |= 0x00004000;
      if (flags & RIGHT_STICK) result |= 0x00008000;
      if (flags & HOME) result |= 0x00010000;
      if (flags & TOUCHPAD_BUTTON) result |= 0x00020000;
      if (flags & MISC_BUTTON) result |= 0x00040000;
      return result;
    }

    std::uint8_t viiper_dpad(std::uint32_t flags) {
      std::uint8_t result = 0;
      if (flags & DPAD_UP) result |= 0x01;
      if (flags & DPAD_DOWN) result |= 0x02;
      if (flags & DPAD_LEFT) result |= 0x04;
      if (flags & DPAD_RIGHT) result |= 0x08;
      return result;
    }

  }  // namespace

  int alloc_gamepad(slots_t &slots, const gamepad_id_t &id, const gamepad_arrival_t &metadata, feedback_queue_t feedback_queue) {
    if (id.globalIndex < 0 || id.globalIndex >= static_cast<int>(slots.size())) {
      BOOST_LOG(warning) << "Invalid VIIPER gamepad index: "sv << id.globalIndex;
      return -1;
    }
    if (!viiper_dualsense::runtime_available()) {
      return -1;
    }

    auto gamepad = std::make_shared<gamepad_t>();
    gamepad->feedback_queue = std::move(feedback_queue);
    gamepad->client_relative_index = id.clientRelativeIndex;
    std::weak_ptr<gamepad_t> weak_gamepad = gamepad;

    gamepad->device = viiper_dualsense::create([weak_gamepad](std::span<const std::uint8_t> report) {
      if (const auto gamepad = weak_gamepad.lock()) {
        controller_diagnostics::record_output_report();
        handle_output_report(*gamepad, report);
      }
    });
    if (!gamepad->device) {
      return -1;
    }
    BOOST_LOG(info) << "Gamepad "sv << id.globalIndex << " is using the VIIPER native USB composite DualSense backend"sv;

    if (!(metadata.capabilities & (LI_CCAP_ACCEL | LI_CCAP_GYRO))) {
      BOOST_LOG(warning) << "Gamepad "sv << id.globalIndex << " is emulating a motion-capable controller, but the client gamepad does not have motion sensors active"sv;
    }
    if (!(metadata.capabilities & LI_CCAP_TOUCHPAD)) {
      BOOST_LOG(warning) << "Gamepad "sv << id.globalIndex << " is emulating a touchpad-capable controller, but the client gamepad does not have a touchpad"sv;
    }
    // A physical USB DualSense publishes input and sensor timestamps every
    // 4 ms. Request the same 250 Hz cadence from capable Extended clients.
    raise_feedback(*gamepad, gamepad_feedback_msg_t::make_motion_event_state(id.clientRelativeIndex, LI_MOTION_TYPE_ACCEL, 250));
    raise_feedback(*gamepad, gamepad_feedback_msg_t::make_motion_event_state(id.clientRelativeIndex, LI_MOTION_TYPE_GYRO, 250));

    slots[id.globalIndex] = std::move(gamepad);
    controller_diagnostics::device_present = true;
    ++controller_diagnostics::device_creates;
    return 0;
  }

  bool has_gamepad(const slots_t &slots, int nr) {
    return nr >= 0 && nr < static_cast<int>(slots.size()) && slots[nr] != nullptr;
  }

  void free_gamepad(slots_t &slots, int nr) {
    if (!has_gamepad(slots, nr)) {
      return;
    }

    // Destroy the device (joining its reader thread) while the slot still owns the
    // gamepad: if the reader held the last reference, the release would run the
    // device destructor on the reader thread and join itself.
    slots[nr]->device.reset();
    slots[nr].reset();
    controller_diagnostics::device_present = false;
    ++controller_diagnostics::device_closes;
    if (std::ranges::none_of(slots, [](const auto &slot) { return slot != nullptr; })) {
      // Enforce the lifecycle invariant even when VIIPER failed to remove its
      // low-level USB import during normal device destruction.
      viiper_dualsense::cleanup_orphaned_devices();
    }
  }

  void gamepad_update(slots_t &slots, int nr, const gamepad_state_t &state) {
    if (!has_gamepad(slots, nr)) {
      return;
    }

    const auto success = slots[nr]->device->set_gamepad(
      state.lsX, state.lsY, state.rsX, state.rsY,
      viiper_buttons(state), viiper_dpad(state.buttonFlags), state.lt, state.rt
    );
    controller_diagnostics::record_state_submit(success);
  }

  void gamepad_touch(slots_t &slots, const gamepad_touch_t &touch) {
    if (!has_gamepad(slots, touch.id.globalIndex)) {
      return;
    }

    auto &gamepad = *slots[touch.id.globalIndex];
    const auto release = [&](std::size_t index) {
      gamepad.device->set_touch(index, false, 0, 0, static_cast<std::uint8_t>(index));
      gamepad.touch_ids[index].reset();
    };

    if (touch.eventType == LI_TOUCH_EVENT_CANCEL_ALL) {
      for (std::size_t index = 0; index < gamepad.touch_ids.size(); ++index) {
        if (gamepad.touch_ids[index]) {
          release(index);
        }
      }
      return;
    }

    auto slot = std::ranges::find(gamepad.touch_ids, touch.pointerId);
    if (touch.eventType == LI_TOUCH_EVENT_DOWN && slot == gamepad.touch_ids.end()) {
      slot = std::ranges::find_if(gamepad.touch_ids, [](const auto &id) {
        return !id.has_value();
      });
      if (slot == gamepad.touch_ids.end()) {
        BOOST_LOG(warning) << "No free VIIPER gamepad touch slots"sv;
        return;
      }
      *slot = touch.pointerId;
    }

    if (slot == gamepad.touch_ids.end()) {
      return;
    }

    const auto index = static_cast<std::size_t>(std::distance(gamepad.touch_ids.begin(), slot));
    if (touch.eventType == LI_TOUCH_EVENT_UP || touch.eventType == LI_TOUCH_EVENT_CANCEL) {
      release(index);
      return;
    }
    if (touch.eventType != LI_TOUCH_EVENT_DOWN && touch.eventType != LI_TOUCH_EVENT_MOVE) {
      return;
    }

    gamepad.device->set_touch(
      index, touch.pressure > 0.5F,
      static_cast<std::uint16_t>(std::lround(std::clamp(touch.x, 0.0F, 1.0F) * 1920.0F)),
      static_cast<std::uint16_t>(std::lround(std::clamp(touch.y, 0.0F, 1.0F) * 1080.0F)),
      static_cast<std::uint8_t>(index)
    );
  }

  void gamepad_motion(slots_t &slots, const gamepad_motion_t &motion) {
    if (!has_gamepad(slots, motion.id.globalIndex)) {
      return;
    }

    if (motion.motionType == LI_MOTION_TYPE_ACCEL || motion.motionType == LI_MOTION_TYPE_GYRO) {
      slots[motion.id.globalIndex]->device->set_motion(motion.motionType == LI_MOTION_TYPE_GYRO, motion.x, motion.y, motion.z);
    }
  }

}  // namespace platf::viiper_gamepad
