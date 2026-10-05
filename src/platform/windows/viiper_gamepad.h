/**
 * @file src/platform/windows/viiper_gamepad.h
 * @brief Gamepad slots backed by the VIIPER native USB DualSense device.
 */
#pragma once

// standard includes
#include <array>
#include <memory>

// local includes
#include "src/platform/common.h"

namespace platf::viiper_gamepad {

  struct gamepad_t;

  /**
   * @brief Virtual gamepad slots, indexed by global gamepad index.
   */
  using slots_t = std::array<std::shared_ptr<gamepad_t>, MAX_GAMEPADS>;

  /**
   * @brief Allocate a VIIPER DualSense in a slot.
   * @return 0 on success, -1 on failure.
   */
  int alloc_gamepad(slots_t &slots, const gamepad_id_t &id, const gamepad_arrival_t &metadata, feedback_queue_t feedback_queue);

  /**
   * @brief Check whether a slot holds a VIIPER DualSense.
   */
  bool has_gamepad(const slots_t &slots, int nr);

  /**
   * @brief Release a slot, removing leftover USB imports once the last one is gone.
   */
  void free_gamepad(slots_t &slots, int nr);

  void gamepad_update(slots_t &slots, int nr, const gamepad_state_t &state);
  void gamepad_touch(slots_t &slots, const gamepad_touch_t &touch);
  void gamepad_motion(slots_t &slots, const gamepad_motion_t &motion);

}  // namespace platf::viiper_gamepad
