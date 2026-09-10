<template>
  <Troubleshooting />
  <ControllerDiagnostics />
</template>

<script>
import Troubleshooting from '@/Troubleshooting.vue';
import ControllerDiagnostics from '../../web/components/ControllerDiagnostics.vue';

export default {
  name: 'TroubleshootingView',
  components: {
    Troubleshooting,
    ControllerDiagnostics,
  },
};
</script>
