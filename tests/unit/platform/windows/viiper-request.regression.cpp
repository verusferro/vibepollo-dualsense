// Standalone Windows regression, run by scripts/build-dualsense.sh.
// Exercises the production request function against ephemeral local peers;
// never connects to the live runtime on port 3242. Logging is stubbed only
// to avoid linking unrelated application infrastructure.

#include <sstream>
#include "src/logging.h"
#undef BOOST_LOG
#define BOOST_LOG(level) std::ostringstream()
#include "src/platform/windows/viiper_dualsense.cpp"

#include <atomic>
#include <cassert>
#include <chrono>
#include <cstdio>
#include <string>
#include <thread>

namespace {
  // request_on_port lives in viiper_dualsense.cpp's anonymous namespace; within
  // this TU it is reachable through the enclosing namespace.
  using platf::viiper_dualsense::request_on_port;
  using platf::viiper_dualsense::connect_timeout_ms;
  using platf::viiper_dualsense::request_timeout_ms;

  enum class peer_mode { silent, drip_then_hang, valid };

  struct listener_t {
    SOCKET server = INVALID_SOCKET;
    std::uint16_t port = 0;
    std::thread worker;
    std::atomic<bool> stop {false};

    void start(peer_mode mode) {
      server = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
      sockaddr_in address {};
      address.sin_family = AF_INET;
      address.sin_port = 0;  // ephemeral
      inet_pton(AF_INET, "127.0.0.1", &address.sin_addr);
      bind(server, reinterpret_cast<sockaddr *>(&address), sizeof(address));
      listen(server, 1);
      int len = sizeof(address);
      getsockname(server, reinterpret_cast<sockaddr *>(&address), &len);
      port = ntohs(address.sin_port);
      worker = std::thread([this, mode] {
        SOCKET peer = accept(server, nullptr, nullptr);
        if (peer == INVALID_SOCKET) return;
        if (mode == peer_mode::valid) {
          // Consume the request through its FIN before replying. Closing a socket
          // with unread request bytes can reset it instead of producing clean EOF.
          char request[128];
          while (recv(peer, request, sizeof(request), 0) > 0) {}
          const char *body = "VIIPER pong";
          send(peer, body, 11, 0);
          shutdown(peer, SD_SEND);
        } else if (mode == peer_mode::drip_then_hang) {
          send(peer, "VIIPER", 6, 0);  // partial banner, then never finish/close
          while (!stop.load()) std::this_thread::sleep_for(std::chrono::milliseconds(100));
        } else {  // silent: accept, never send or close
          while (!stop.load()) std::this_thread::sleep_for(std::chrono::milliseconds(100));
        }
        closesocket(peer);
      });
    }

    void shutdown_now() {
      stop.store(true);
      if (server != INVALID_SOCKET) closesocket(server);
      if (worker.joinable()) worker.join();
    }
  };

  long elapsed_ms(std::chrono::steady_clock::time_point start) {
    return static_cast<long>(std::chrono::duration_cast<std::chrono::milliseconds>(
      std::chrono::steady_clock::now() - start).count());
  }
}  // namespace

int main() {
  WSADATA wsa {};
  WSAStartup(MAKEWORD(2, 2), &wsa);

  // (a) dead port: bind then close so nothing listens -> fail fast, empty.
  std::uint16_t dead_port = 0;
  {
    SOCKET s = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    sockaddr_in a {};
    a.sin_family = AF_INET;
    inet_pton(AF_INET, "127.0.0.1", &a.sin_addr);
    bind(s, reinterpret_cast<sockaddr *>(&a), sizeof(a));
    int len = sizeof(a);
    getsockname(s, reinterpret_cast<sockaddr *>(&a), &len);
    dead_port = ntohs(a.sin_port);
    closesocket(s);
  }
  auto t0 = std::chrono::steady_clock::now();
  assert(request_on_port(dead_port, "ping").empty());
  assert(elapsed_ms(t0) < connect_timeout_ms + 1500);

  // (b) silent accept: bounded timeout, empty result.
  {
    listener_t l;
    l.start(peer_mode::silent);
    t0 = std::chrono::steady_clock::now();
    const auto r = request_on_port(l.port, "ping");
    const auto took = elapsed_ms(t0);
    l.shutdown_now();
    assert(r.empty());
    assert(took >= request_timeout_ms - 200);
    assert(took < request_timeout_ms + 1500);
  }

  // (c) partial "VIIPER" banner then hang: must NOT be accepted as a response.
  {
    listener_t l;
    l.start(peer_mode::drip_then_hang);
    const auto r = request_on_port(l.port, "ping");
    l.shutdown_now();
    assert(r.empty());  // truncated banner rejected -> no false runtime_available()
  }

  // (d) valid response + clean FIN: full body returned.
  {
    listener_t l;
    l.start(peer_mode::valid);
    const auto r = request_on_port(l.port, "ping");
    l.shutdown_now();
    assert(r == "VIIPER pong");
  }

  WSACleanup();
  std::puts("[ok] issue 5: bounded request dead/silent/drip -> empty, valid -> body");
  return 0;
}
