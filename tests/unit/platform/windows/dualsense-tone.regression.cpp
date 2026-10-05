// Standalone Windows regression, run by scripts/build-dualsense.sh.
// Exercises the production rendering loop with failure-injectable COM clients;
// never opens a physical audio endpoint. Logging, the unused restart hook and the
// endpoint matcher are stubbed only to avoid linking unrelated application infrastructure.

#include <initguid.h>
#include <sstream>
#include "src/logging.h"
#undef BOOST_LOG
#define BOOST_LOG(level) std::ostringstream()
#include "src/platform/windows/dualsense_audio_test.cpp"
namespace platf::dualsense_audio {
  void request_capture_restart() {}
  bool is_viiper_dualsense_endpoint(IMMDevice *) { return false; }
  IMMDevice *find_endpoint(IMMDeviceEnumerator *) { return nullptr; }
}

#include <cassert>
#include <chrono>
#include <cstdio>
#include <vector>

namespace {
  using platf::dualsense_audio::render_tone;
  using platf::dualsense_audio::channel_count;
  using platf::dualsense_audio::sample_rate;

  // Minimal fake render client: only GetBuffer/ReleaseBuffer are exercised.
  struct fake_render_t: IAudioRenderClient {
    HRESULT get_hr = S_OK;
    HRESULT release_hr = S_OK;
    std::vector<BYTE> scratch;

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID, void **) override { return E_NOINTERFACE; }
    ULONG STDMETHODCALLTYPE AddRef() override { return 1; }
    ULONG STDMETHODCALLTYPE Release() override { return 1; }
    HRESULT STDMETHODCALLTYPE GetBuffer(UINT32, BYTE **ppData) override {
      if (FAILED(get_hr)) return get_hr;
      *ppData = scratch.data();
      return S_OK;
    }
    HRESULT STDMETHODCALLTYPE ReleaseBuffer(UINT32, DWORD) override { return release_hr; }
  };

  // Minimal fake audio client: only GetCurrentPadding is exercised by
  // render_tone (Start/Stop stay in play_test_tone). Everything else stubs out.
  struct fake_client_t: IAudioClient {
    HRESULT padding_hr = S_OK;
    UINT32 padding_val = 0;

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID, void **) override { return E_NOINTERFACE; }
    ULONG STDMETHODCALLTYPE AddRef() override { return 1; }
    ULONG STDMETHODCALLTYPE Release() override { return 1; }
    HRESULT STDMETHODCALLTYPE Initialize(AUDCLNT_SHAREMODE, DWORD, REFERENCE_TIME,
                                         REFERENCE_TIME, const WAVEFORMATEX *, LPCGUID) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE GetBufferSize(UINT32 *) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE GetStreamLatency(REFERENCE_TIME *) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE GetCurrentPadding(UINT32 *pNumPaddingFrames) override {
      if (FAILED(padding_hr)) return padding_hr;
      *pNumPaddingFrames = padding_val;
      return S_OK;
    }
    HRESULT STDMETHODCALLTYPE IsFormatSupported(AUDCLNT_SHAREMODE, const WAVEFORMATEX *,
                                                WAVEFORMATEX **) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE GetMixFormat(WAVEFORMATEX **) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE GetDevicePeriod(REFERENCE_TIME *, REFERENCE_TIME *) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE Start() override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE Stop() override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE Reset() override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE SetEventHandle(HANDLE) override { return E_NOTIMPL; }
    HRESULT STDMETHODCALLTYPE GetService(REFIID, void **) override { return E_NOTIMPL; }
  };

  long elapsed_ms(std::chrono::steady_clock::time_point start) {
    return static_cast<long>(std::chrono::duration_cast<std::chrono::milliseconds>(
      std::chrono::steady_clock::now() - start).count());
  }
}  // namespace

int main() {
  const UINT32 buffer_frames = 480;
  const int channel = -1;
  const std::uint32_t duration_ms = 100;  // total_frames = sample_rate * 100/1000

  fake_render_t render;
  render.scratch.resize(static_cast<std::size_t>(buffer_frames) * channel_count * sizeof(std::int16_t));
  fake_client_t client;

  // Healthy: padding 0 -> full buffer available each iter -> completes.
  client.padding_hr = S_OK;
  client.padding_val = 0;
  render.get_hr = S_OK;
  render.release_hr = S_OK;
  assert(render_tone(&client, &render, channel, duration_ms, buffer_frames) == 0);

  // GetCurrentPadding failure -> -6.
  client.padding_hr = E_FAIL;
  assert(render_tone(&client, &render, channel, duration_ms, buffer_frames) == -6);
  client.padding_hr = S_OK;

  // GetBuffer failure -> -8.
  render.get_hr = AUDCLNT_E_BUFFER_TOO_LARGE;
  assert(render_tone(&client, &render, channel, duration_ms, buffer_frames) == -8);
  render.get_hr = S_OK;

  // ReleaseBuffer failure -> -9.
  render.release_hr = E_FAIL;
  assert(render_tone(&client, &render, channel, duration_ms, buffer_frames) == -9);
  render.release_hr = S_OK;

  // Wedged endpoint: padding always full -> available 0 -> deadline (-7), bounded.
  client.padding_val = buffer_frames;
  auto t0 = std::chrono::steady_clock::now();
  assert(render_tone(&client, &render, channel, duration_ms, buffer_frames) == -7);
  const auto took = elapsed_ms(t0);
  assert(took >= duration_ms);            // ran the requested window
  assert(took < duration_ms + 2000);      // but stayed bounded

  std::puts("[ok] issue 7: render_tone -6/-8/-9 propagate, wedged -> -7 bounded");
  return 0;
}
