<script setup lang="ts">
import { onMounted, onUnmounted, ref } from 'vue';
import { apiGet, apiPost, type ApiPayload } from '../api/client';

const diagnostics = ref<Record<string, number | string | boolean | null> | null>(null);
const error = ref('');
const result = ref('');
const busy = ref(false);
let timer: ReturnType<typeof setTimeout> | undefined;
let disposed = false;
async function refresh() {
  try {
    diagnostics.value = await apiGet('/api/controller-diagnostics');
    error.value = '';
  } catch (cause) {
    error.value = String(cause);
  }
}
async function poll() {
  await refresh();
  if (!disposed) timer = setTimeout(poll, 1000);
}
async function audioAction(payload: ApiPayload) {
  busy.value = true;
  result.value = '';
  try {
    const response = await apiPost<{ status: boolean; result?: string }>('/api/controller-diagnostics/dualsense-audio', payload);
    result.value = response.status ? 'Audio action completed.' : `Audio action failed: ${response.result ?? 'unknown error'}`;
    await refresh();
  } catch (cause) {
    result.value = String(cause);
  } finally {
    busy.value = false;
  }
}
onMounted(() => void poll());
onUnmounted(() => { disposed = true; clearTimeout(timer); });
</script>

<template>
  <section class="controller-diagnostics" aria-labelledby="controller-pipeline">
    <h2 id="controller-pipeline">Native DualSense controller pipeline</h2>
    <p>Extended client → Vibepollo → VIIPER → virtual DualSense. Live counters refresh every second.</p>
    <p v-if="error" role="alert">Diagnostics unavailable: {{ error }}</p>
    <template v-if="diagnostics">
      <dl class="controller-summary">
        <dt>Client packets</dt><dd>{{ diagnostics.client_packets }}</dd>
        <dt>Host submissions (successful / failed)</dt><dd>{{ diagnostics.submit_successes }} / {{ diagnostics.submit_failures }}</dd>
        <dt>Virtual device</dt><dd>{{ diagnostics.device_present ? 'Present' : 'Missing' }}</dd>
        <dt>Output feedback reports</dt><dd>{{ diagnostics.output_reports }}</dd>
        <dt>DualSense audio (captured / sent)</dt><dd>{{ diagnostics.dualsense_audio_packets_captured }} / {{ diagnostics.dualsense_audio_packets_sent }}</dd>
        <dt>Client microphone packets</dt><dd>{{ diagnostics.microphone_packets_received }}</dd>
        <dt>Steam Streaming Microphone</dt><dd>{{ !diagnostics.microphone_driver_checked ? 'Not probed yet' : diagnostics.microphone_driver_found ? 'Found' : 'Missing' }}</dd>
      </dl>
      <h3>DualSense audio and HD haptics test</h3>
      <p>{{ diagnostics.dualsense_audio_endpoint_name || 'No endpoint' }} — {{ diagnostics.dualsense_audio_endpoint_quad ? '48 kHz / four channels' : 'Endpoint missing or unexpected format' }}</p>
      <div class="controller-actions">
        <button v-for="test in [{ label: 'Speaker', channel: 0 }, { label: 'Haptic left', channel: 2 }, { label: 'Haptic right', channel: 3 }]" :key="test.channel" :disabled="busy" @click="audioAction({ action: 'tone', channel: test.channel })">{{ test.label }}</button>
        <button :disabled="busy" @click="audioAction({ action: 'tone', channel: -1 })">All four channels</button>
        <button :disabled="busy" @click="audioAction({ action: 'reset' })">Reset / wake audio pipeline</button>
        <button :disabled="busy" @click="audioAction({ action: 'mirror', enabled: !diagnostics.dualsense_audio_mirror_active })">{{ diagnostics.dualsense_audio_mirror_active ? 'Stop' : 'Start' }} Windows audio mirror</button>
        <button :disabled="busy" @click="audioAction({ action: 'microphone-monitor', enabled: !diagnostics.microphone_monitor_enabled })">{{ diagnostics.microphone_monitor_enabled ? 'Stop' : 'Start' }} microphone monitor</button>
      </div>
      <p>Tests only: tones last 1.2 seconds. The mirror duplicates Windows audio into speaker and haptic channels until stopped or the host exits. Microphone monitoring plays through the host speakers; use headphones to avoid feedback.</p>
      <p role="status">{{ result }}</p>
      <details><summary>All controller, audio and microphone counters</summary><dl class="controller-summary"><template v-for="(value, key) in diagnostics" :key="key"><dt>{{ key }}</dt><dd>{{ value }}</dd></template></dl></details>
    </template>
  </section>
</template>

<style scoped>
.controller-diagnostics { padding: 1.25rem; margin-block: 1rem; border: 1px solid currentColor; border-radius: .5rem; }
.controller-summary { display: grid; grid-template-columns: minmax(0, 2fr) minmax(0, 1fr); gap: .4rem 1rem; overflow-wrap: anywhere; }
.controller-summary dd { margin: 0; }
.controller-actions { display: flex; flex-wrap: wrap; gap: .5rem; }
.controller-actions button { padding: .5rem .75rem; font: inherit; cursor: pointer; }
.controller-actions button:disabled { cursor: wait; }
</style>
