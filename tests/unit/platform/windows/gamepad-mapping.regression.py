#!/usr/bin/env python3
"""Run Windows selection/negotiation without drivers: python3 <this file>.

Compile the production decision blocks with device allocation stubbed. This
checks mapping and acknowledgement, not HID device creation or physical input.
"""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[4]
windows = (root / "src/platform/windows/input.cpp").read_text()
start = windows.index('    if (config::input.gamepad == "ds5"sv ||', windows.index('  int alloc_gamepad(input_t'))
selection = windows[start:windows.index('    if (selectedGamepadType == Xbox360Wired)', start)]
input_source = (root / "src/input.cpp").read_text()
start = input_source.index('      accepted = requested;')
negotiation = input_source[start:input_source.index('      BOOST_LOG(info)', start)]
source = r'''
#include <cassert>
#include <cstdint>
#include <iostream>
#include <string>
#include <utility>
using namespace std::literals;
struct NullLog { template<class T> NullLog &operator<<(const T &) { return *this; } };
#define BOOST_LOG(x) NullLog{}
namespace config { struct { std::string gamepad, ds4_client_profile; bool motion_as_ds4=true, touchpad_as_ds4=true; } input; }
constexpr int LI_CTYPE_PS=2, LI_CTYPE_XBOX=1;
namespace platf { constexpr int LI_CTYPE_PS4_EXTENDED=4, LI_CTYPE_PS5_EXTENDED=5; }
using namespace platf;
constexpr int LI_CCAP_ACCEL=4, LI_CCAP_GYRO=8, LI_CCAP_TOUCHPAD=16;
enum VIGEM_TARGET_TYPE { Xbox360Wired=1, DualShock4Wired=2 };
struct ID { int globalIndex=0; };
struct Metadata { int type, capabilities=28; };
struct Raw { bool vigem=true; int virtualhid=0; };
namespace virtualhid { int alloc_gamepad(int, ID, Metadata, int) { return 3; } }
int route(int type) {
  Raw r; auto raw=&r; ID id; Metadata metadata{type}; int feedback_queue=0;
''' + selection + r'''
  return selectedGamepadType;
}
std::pair<int,int> negotiate(int requested) {
  int accepted=0, controller_type=0;
''' + negotiation + r'''
  return {accepted, controller_type};
}
int main() {
  int cases=0;
  for (auto global : {"auto", "x360", "ds4", "ds5"}) {
    for (auto preference : {"ds4", "x360"}) {
      config::input.gamepad=global;
      config::input.ds4_client_profile=preference;
      for (int request : {1, 2, 3}) {
        const int expected=config::input.gamepad=="auto"
          ? (request==2 && config::input.ds4_client_profile=="x360" ? 1 : request)
          : (config::input.gamepad=="x360" ? 1 : config::input.gamepad=="ds4" ? 2 : 3);
        const int original_type=request==1 ? LI_CTYPE_XBOX : request==2 ? LI_CTYPE_PS4_EXTENDED : LI_CTYPE_PS5_EXTENDED;
        const auto [accepted, type]=negotiate(request);
        assert(route(original_type)==expected);
        assert(accepted==expected);
        assert(route(type)==expected);
        ++cases;
      }
    }
  }
  std::cout << cases << " mapping/acknowledgement combinations passed" << std::endl;
}
'''
with tempfile.TemporaryDirectory() as directory:
    path = Path(directory)
    cpp, exe = path / "mapping.cpp", path / "mapping"
    cpp.write_text(source)
    subprocess.run(["g++", "-std=c++17", "-Wall", "-Wextra", "-Werror", str(cpp), "-o", str(exe)], check=True)
    subprocess.run([str(exe)], check=True)
