<script setup lang="ts" name="LabelsView">
import { computed, onMounted, onUnmounted, ref, watch } from "vue";
import { useRoute, useRouter } from "vue-router";
import { api, type LabelSheet } from "@/api";
import { useRecordsStore } from "@/stores/records";
import {
  addLabels,
  labelsFor,
  nextInSeries,
  parseLabels,
  runOfCodes,
} from "@/labels";

const SITE_KEY = "label_site";

const route = useRoute();
const router = useRouter();
const recordsStore = useRecordsStore();

const sheet = ref<LabelSheet | null>(null);
const list = ref("");
const names = ref(false);
const first = ref("");
const count = ref(30);
const copies = ref(1);
const outline = ref(false);
const site = ref(localStorage.getItem(SITE_KEY) || location.origin);
/** Cells of the first sheet already used, from 1. */
const used = ref(new Set<number>());

const making = ref(false);
const result = ref<{ url: string; sheets: number; warnings: string[] } | null>(
  null,
);

const labels = computed(() => parseLabels(list.value));
const cells = computed(() =>
  sheet.value ? sheet.value.columns * sheet.value.rows : 0,
);

const container = computed(() => {
  const id = Number(route.query.r);
  return id ? recordsStore.recordMap[id] : undefined;
});
const inside = computed(() =>
  recordsStore.allRecords
    .filter((r) => (r.ParentID ?? 0) === (container.value?.ID ?? 0))
    .sort((a, b) =>
      (a.ReferenceNumber ?? "").localeCompare(
        b.ReferenceNumber ?? "",
        undefined,
        { numeric: true },
      ),
    ),
);
const insideLabels = computed(() => labelsFor(inside.value, names.value));
const run = computed(() =>
  runOfCodes(first.value, Math.min(Math.max(count.value || 0, 0), 3000)),
);

/** Cells of the first sheet these labels will fill. */
const filled = computed(() => {
  const out = new Set<number>();
  const total = labels.value.length * (copies.value || 1);
  for (let c = 1; c <= cells.value && out.size < total; c++)
    if (!used.value.has(c)) out.add(c);
  return out;
});

function suggestFirst(): void {
  first.value = nextInSeries([
    ...recordsStore.allRecords.map((r) => r.ReferenceNumber ?? ""),
    ...labels.value.map((l) => l.code),
  ]);
}

function addRun(): void {
  list.value = addLabels(
    list.value,
    run.value.map((code) => ({ code })),
  );
  suggestFirst();
}

// Dragging marks every cell passed over the way the first one went.
let marking: boolean | null = null;
function mark(cell: number): void {
  if (marking === null || used.value.has(cell) === marking) return;
  const next = new Set(used.value);
  if (marking) next.add(cell);
  else next.delete(cell);
  used.value = next;
}
function startMarking(cell: number, e: PointerEvent): void {
  marking = !used.value.has(cell);
  mark(cell);
  // Touch would otherwise send every move to the first cell.
  (e.target as HTMLElement).releasePointerCapture?.(e.pointerId);
}
function onMove(e: PointerEvent): void {
  if (marking === null) return;
  const cell = (
    document.elementFromPoint(e.clientX, e.clientY) as HTMLElement | null
  )?.dataset.cell;
  if (cell) mark(Number(cell));
}
function stopMarking(): void {
  marking = null;
}
function toggle(cell: number): void {
  marking = !used.value.has(cell);
  mark(cell);
  marking = null;
}

function clearResult(): void {
  if (result.value) URL.revokeObjectURL(result.value.url);
  result.value = null;
}

let edits = 0;
watch([list, copies, outline, site, used], () => {
  edits++;
  clearResult();
});

async function make(): Promise<void> {
  const edit = edits;
  making.value = true;
  try {
    const made = await api.renderLabels({
      site: site.value,
      labels: labels.value,
      repeat: copies.value || 1,
      skip: [...used.value].join(","),
      outline: outline.value,
    });
    if (edit !== edits) return;
    localStorage.setItem(SITE_KEY, site.value);
    const bytes = Uint8Array.from(atob(made.pdf), (c) => c.charCodeAt(0));
    clearResult();
    result.value = {
      url: URL.createObjectURL(new Blob([bytes], { type: "application/pdf" })),
      sheets: made.sheets,
      warnings: made.warnings,
    };
  } catch {
    // apiFetch has shown it.
  } finally {
    making.value = false;
  }
}

function back(): void {
  router.push({ path: "/", query: route.query });
}

onMounted(async () => {
  window.addEventListener("pointermove", onMove);
  window.addEventListener("pointerup", stopMarking);
  window.addEventListener("pointercancel", stopMarking);
  try {
    sheet.value = await api.getLabelSheet();
  } catch {
    // apiFetch has shown it.
  }
  if (recordsStore.allRecords.length === 0) await recordsStore.reload();
  if (!first.value) suggestFirst();
});
onUnmounted(() => {
  window.removeEventListener("pointermove", onMove);
  window.removeEventListener("pointerup", stopMarking);
  window.removeEventListener("pointercancel", stopMarking);
  clearResult();
});

const field =
  "w-full rounded-lg border border-gray-300 bg-white px-3 py-2 text-sm dark:border-gray-600 dark:bg-gray-800";
const button =
  "rounded-lg bg-gray-200 px-3 py-2 text-sm font-medium hover:bg-gray-300 disabled:opacity-50 dark:bg-gray-700 dark:hover:bg-gray-600";
const hint = "text-xs text-gray-500 dark:text-gray-400";
</script>

<template>
  <div
    class="min-h-screen bg-gray-50 text-gray-900 dark:bg-gray-900 dark:text-white"
  >
    <div class="container mx-auto px-4 py-4">
      <div class="flex items-center gap-4 pb-6">
        <button
          type="button"
          class="text-sm text-blue-600 hover:underline dark:text-sky-400"
          @click="back"
        >
          ← Back
        </button>
        <h1 class="text-2xl font-semibold">Labels</h1>
      </div>

      <div class="grid gap-8 lg:grid-cols-2">
        <form class="flex flex-col gap-5" @submit.prevent="make">
          <div>
            <h2 class="pb-1 text-sm font-medium">New numbers</h2>
            <div class="flex items-end gap-2">
              <label class="grow">
                <span :class="hint">First</span>
                <input v-model="first" :class="field" placeholder="BOX1" />
              </label>
              <label class="w-24">
                <span :class="hint">How many</span>
                <input
                  v-model.number="count"
                  type="number"
                  min="1"
                  max="3000"
                  :class="field"
                />
              </label>
              <button
                type="button"
                :class="button"
                :disabled="run.length === 0"
                @click="addRun"
              >
                Add
              </button>
            </div>
            <p v-if="run.length > 1" :class="hint" class="pt-1">
              {{ run[0] }} to {{ run[run.length - 1] }}
            </p>
            <p v-else-if="first && run.length === 0" :class="hint" class="pt-1">
              Must end in a number
            </p>
          </div>

          <div>
            <h2 class="pb-1 text-sm font-medium">Existing items</h2>
            <div class="flex flex-wrap items-center gap-2">
              <button
                v-if="container?.ReferenceNumber"
                type="button"
                :class="button"
                @click="list = addLabels(list, labelsFor([container], names))"
              >
                Add {{ container.Title || container.ReferenceNumber }}
              </button>
              <button
                type="button"
                :class="button"
                :disabled="insideLabels.length === 0"
                @click="list = addLabels(list, insideLabels)"
              >
                Add {{ insideLabels.length }} in
                {{
                  container
                    ? container.Title || container.ReferenceNumber || "here"
                    : "World"
                }}
              </button>
              <label class="flex items-center gap-2 text-sm">
                <input v-model="names" type="checkbox" />
                Print their names
              </label>
            </div>
            <p
              v-if="insideLabels.length < inside.length"
              :class="hint"
              class="pt-1"
            >
              {{ inside.length - insideLabels.length }} without a reference
              number can’t have a label
            </p>
          </div>

          <label>
            <span class="block pb-1 text-sm font-medium"
              >Labels ({{ labels.length }})</span
            >
            <textarea
              v-model="list"
              rows="10"
              spellcheck="false"
              :class="field"
              class="font-mono"
            ></textarea>
            <span :class="hint"
              >One a line. “BOX1 | Winter clothes” prints that name in place of
              the number.</span
            >
          </label>

          <label>
            <span class="block pb-1 text-sm font-medium"
              >Address in the QR codes</span
            >
            <input v-model="site" type="url" :class="field" />
          </label>

          <div class="flex flex-wrap items-center gap-4">
            <label class="flex items-center gap-2 text-sm">
              Copies of each
              <input
                v-model.number="copies"
                type="number"
                min="1"
                max="100"
                :class="field"
                class="!w-20"
              />
            </label>
            <label class="flex items-center gap-2 text-sm">
              <input v-model="outline" type="checkbox" />
              Outline each label, to test on plain paper
            </label>
          </div>

          <button
            type="submit"
            class="rounded-lg bg-blue-600 px-4 py-2 font-medium text-white hover:bg-blue-700 disabled:opacity-50"
            :disabled="
              making || labels.length === 0 || used.size === cells || !site
            "
          >
            {{ making ? "Making…" : "Make PDF" }}
          </button>
        </form>

        <div class="flex flex-col gap-4">
          <template v-if="result">
            <p class="text-sm">
              {{ result.sheets }}
              {{ result.sheets === 1 ? "sheet" : "sheets" }}. Print at actual
              size (100%), not “fit to page”.
              <a
                :href="result.url"
                target="_blank"
                class="text-blue-600 hover:underline dark:text-sky-400"
                >Open</a
              >
              ·
              <a
                :href="result.url"
                download="labels.pdf"
                class="text-blue-600 hover:underline dark:text-sky-400"
                >Download</a
              >
            </p>
            <ul
              v-if="result.warnings.length"
              class="max-h-40 list-disc overflow-y-auto rounded-lg bg-yellow-100 p-3 pl-7 text-sm text-yellow-900"
            >
              <li v-for="w in result.warnings" :key="w">{{ w }}</li>
            </ul>
            <iframe
              :src="result.url"
              title="Labels"
              class="h-[80vh] w-full rounded-lg border border-gray-300 dark:border-gray-600"
            ></iframe>
          </template>

          <div v-if="sheet">
            <h2 class="text-sm font-medium">First sheet</h2>
            <p :class="hint" class="pb-2">
              Click or drag over labels already used.
              <button
                v-if="used.size"
                type="button"
                class="text-blue-600 hover:underline dark:text-sky-400"
                @click="used = new Set()"
              >
                Clear
              </button>
            </p>
            <div
              class="grid max-w-md touch-none gap-1 rounded-lg border border-gray-300 bg-white p-3 select-none dark:border-gray-600 dark:bg-gray-800"
              :style="{
                gridTemplateColumns: `repeat(${sheet.columns}, 1fr)`,
                gridTemplateRows: `repeat(${sheet.rows}, auto)`,
                gridAutoFlow: sheet.byColumn ? 'column' : 'row',
              }"
            >
              <button
                v-for="cell in cells"
                :key="cell"
                type="button"
                :data-cell="cell"
                :aria-pressed="used.has(cell)"
                :aria-label="`Label ${cell} used`"
                class="rounded border px-2 text-xs"
                :class="
                  used.has(cell)
                    ? 'border-gray-300 bg-gray-300 text-gray-500 line-through dark:border-gray-600 dark:bg-gray-600'
                    : filled.has(cell)
                      ? 'border-blue-500 bg-blue-500 text-white'
                      : 'border-gray-300 dark:border-gray-600'
                "
                :style="{
                  aspectRatio: `${sheet.labelWidth} / ${sheet.labelHeight}`,
                }"
                @pointerdown.prevent="startMarking(cell, $event)"
                @keydown.enter.prevent="toggle(cell)"
                @keydown.space.prevent="toggle(cell)"
              >
                {{ cell }}
              </button>
            </div>
          </div>
        </div>
      </div>
    </div>
  </div>
</template>
