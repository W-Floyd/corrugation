<script setup lang="ts">
import { onMounted, ref, watch } from "vue";
import { useRouter, useRoute } from "vue-router";
import { useRecordsStore } from "@/stores/records";
import { useAuthStore } from "@/stores/auth";
import ToastContainer from "@/components/ToastContainer.vue";
import LoginView from "@/views/LoginView.vue";
import SettingsView from "@/views/SettingsView.vue";
import LabelsView from "@/views/LabelsView.vue";
import RecordsView from "@/views/RecordsView.vue";

const routerReady = ref(false);
const router = useRouter();
const route = useRoute();
const recordsStore = useRecordsStore();
const authStore = useAuthStore();
let wsConnected = false;

function maybeConnectWS() {
  if (wsConnected || route.name === "login" || route.name === "callback")
    return;
  wsConnected = true;
  recordsStore.connectWS();
  authStore.fetchConfig();
}

onMounted(() => {
  router.isReady().then(() => {
    routerReady.value = true;
    if (DEBUG)
      console.log(
        "[app] router ready, route:",
        route.name,
        "token:",
        !!localStorage.getItem("auth_token"),
      );
    maybeConnectWS();
  });
});

watch(() => route.name, maybeConnectWS);
</script>

<template>
  <template v-if="routerReady">
    <ToastContainer />

    <LoginView v-if="route.name === 'login'" />

    <RouterView v-else-if="route.name === 'callback'" />

    <SettingsView v-else-if="route.name === 'settings'" />

    <LabelsView v-else-if="route.name === 'labels'" />

    <RecordsView v-else />
  </template>
</template>
