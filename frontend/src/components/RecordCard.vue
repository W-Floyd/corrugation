<script setup lang="ts" name="RecordCard">
import { ref, computed, watch, nextTick, onUnmounted } from "vue";
import { useRecordsStore } from "@/stores/records";
import { useCameraStore } from "@/stores/camera";
import { useToastsStore } from "@/stores/toasts";
import { api } from "@/api";
import { nextWithPrefix } from "@/labels";
import type { BackendRecord } from "@/api/types";
import KbdHint from "@/components/KbdHint.vue";
import ArtifactImage from "@/components/ArtifactImage.vue";
import TrashCanIcon from "vue-material-design-icons/TrashCan.vue";
import FolderMoveIcon from "vue-material-design-icons/FolderMove.vue";
import PencilIcon from "vue-material-design-icons/Pencil.vue";
import CameraIcon from "vue-material-design-icons/Camera.vue";
import CameraPlusIcon from "vue-material-design-icons/CameraPlus.vue";
import PlusIcon from "vue-material-design-icons/Plus.vue";
import CheckIcon from "vue-material-design-icons/Check.vue";
import CloseIcon from "vue-material-design-icons/Close.vue";
import ArrowUpIcon from "vue-material-design-icons/ArrowUp.vue";
import AlertIcon from "vue-material-design-icons/Alert.vue";
import ImageSearchIcon from "vue-material-design-icons/ImageSearch.vue";
import BrainIcon from "vue-material-design-icons/Brain.vue";

const props = defineProps<{
  appRecord: BackendRecord;
  isSelected?: boolean;
  showHint?: boolean;
  startEdit?: boolean;
  confirmDelete?: boolean;
  confirmMove?: boolean;
}>();

const emit = defineEmits<{
  recordUpdated: [appRecord: BackendRecord];
  createChild: [locationId: number];
  requestMove: [recordId: number];
  select: [];
  editStarted: [];
  editEnded: [];
  deleteConfirmed: [];
  deleteCancelled: [];
  requestDelete: [];
  moveConfirmed: [newLocation: number];
  moveCancelled: [];
}>();

const recordsStore = useRecordsStore();
const cameraStore = useCameraStore();
const toastsStore = useToastsStore();

const cardEl = ref<HTMLElement | null>(null);
const nameInputEl = ref<HTMLInputElement | null>(null);
const editMode = ref(false);
const localRecord = ref<BackendRecord>({
  ...props.appRecord,
});
const pendingDeletions = ref<Set<number>>(new Set());

const isDragOver = ref(false);
const isDragging = ref(false);
const pointerOnEditable = ref(false);

const childDragReadyId = ref<number | null>(null);
let childDragTimer: ReturnType<typeof setTimeout> | null = null;
const draggingChildId = ref<number | null>(null);
const isDragOverChildren = ref(false);

const handleChildDragStart = (e: DragEvent, childId: number): void => {
  e.stopPropagation();
  e.dataTransfer?.setData("recordId", childId.toString());
  if (e.dataTransfer) e.dataTransfer.effectAllowed = "move";
  draggingChildId.value = childId;
};

const handleChildDragEnd = (): void => {
  draggingChildId.value = null;
};

const handleChildDragOver = (e: DragEvent, childId: number): void => {
  e.preventDefault();
  e.stopPropagation();
  if (e.dataTransfer) e.dataTransfer.dropEffect = "move";
  if (childDragReadyId.value === childId) return;
  if (childDragTimer !== null) return;
  childDragTimer = setTimeout(() => {
    childDragReadyId.value = childId;
    childDragTimer = null;
  }, 1000);
};

const handleChildDragLeave = (e: DragEvent): void => {
  if ((e.currentTarget as HTMLElement).contains(e.relatedTarget as Node))
    return;
  if (childDragTimer !== null) {
    clearTimeout(childDragTimer);
    childDragTimer = null;
  }
  childDragReadyId.value = null;
};

const handleChildDrop = async (
  e: DragEvent,
  childId: number,
): Promise<void> => {
  e.stopPropagation();
  if (childDragTimer !== null) {
    clearTimeout(childDragTimer);
    childDragTimer = null;
  }
  childDragReadyId.value = null;
  if (!e.dataTransfer?.getData("recordId")) return;
  const recordId = parseInt(e.dataTransfer.getData("recordId"), 10);
  if (isNaN(recordId) || recordId === childId) return;
  try {
    await api.moveRecord(recordId, childId);
    await recordsStore.reload();
    toastsStore.add("Record moved", "info");
  } catch {
    toastsStore.add("Failed to move record");
  }
};
const isDraggable = computed(
  () =>
    !pointerOnEditable.value &&
    !editMode.value &&
    !props.confirmDelete &&
    !props.confirmMove,
);

const handlePointerDown = (e: PointerEvent): void => {
  pointerOnEditable.value = !!(e.target as HTMLElement).closest(
    "input, textarea, [contenteditable]",
  );
};

const handlePointerUp = (): void => {
  pointerOnEditable.value = false;
};

const handleDragStart = (e: DragEvent): void => {
  const el = cardEl.value;
  if (!el) return;
  e.dataTransfer?.setData("recordId", props.appRecord.ID.toString());
  if (e.dataTransfer) e.dataTransfer.effectAllowed = "move";
  isDragging.value = true;
};

const handleDragEnd = (): void => {
  isDragging.value = false;
};

const handleDragOver = (e: DragEvent): void => {
  e.preventDefault();
  if (e.dataTransfer) e.dataTransfer.dropEffect = "move";
  isDragOver.value = true;
};

const handleDragLeave = (e: DragEvent): void => {
  if (!(e.currentTarget as HTMLElement)?.contains(e.relatedTarget as Node)) {
    isDragOver.value = false;
    isDragOverChildren.value = false;
  }
};

const handleDrop = async (e: DragEvent): Promise<void> => {
  e.preventDefault();
  isDragOver.value = false;
  const draggedId = parseInt(e.dataTransfer?.getData("recordId") ?? "");
  if (isNaN(draggedId) || draggedId === props.appRecord.ID) return;
  if (isDescendantOf(props.appRecord.ID, draggedId)) return;
  // Child dragged back over its own children box — leave it where it is
  if (draggingChildId.value !== null && isDragOverChildren.value) return;
  // Child being dragged out → move to this card's parent level, not into the card
  const targetId =
    draggingChildId.value !== null
      ? props.appRecord.ParentID
      : props.appRecord.ID;
  try {
    await api.moveRecord(draggedId, targetId ?? 0);
    await recordsStore.reload();
    toastsStore.add("Record moved", "info");
  } catch {
    toastsStore.add("Failed to move record");
  }
};

const moveTargetLocation = ref<number>(0);
const moveSearchInputRef = ref<HTMLInputElement | null>(null);
const nextRefPlaceholder = ref<string | null>(null);

const nameIsWrongNumber = computed(() => {
  const n = localRecord.value.Title;
  return !!n && /^\d+$/.test(n) && parseInt(n, 10) !== props.appRecord.ID;
});

const nameRefMismatch = computed(() => {
  const n = localRecord.value.Title;
  const r = localRecord.value.ReferenceNumber;
  return !!n && !!r && /^\d+$/.test(n) && /^\d+$/.test(r) && n !== r;
});

const refTaken = computed(() => {
  const v = localRecord.value.ReferenceNumber?.trim();
  if (!v) return false;
  return Object.values(recordsStore.recordMap).some(
    (e) => e.ID !== props.appRecord.ID && e.ReferenceNumber === v,
  );
});

const readyRef = computed(() =>
  editMode.value
    ? nextWithPrefix(
        localRecord.value.ReferenceNumber ?? "",
        recordsStore.allRecords
          .filter((r) => r.ID !== props.appRecord.ID)
          .map((r) => r.ReferenceNumber ?? ""),
      )
    : undefined,
);

const completeRef = (e: Event): void => {
  if (!readyRef.value) return;
  e.preventDefault();
  localRecord.value.ReferenceNumber = readyRef.value;
};

watch(editMode, async (on) => {
  if (on) {
    nextRefPlaceholder.value = String(
      await api.nextReferenceNumber([localRecord.value.ID]),
    );
  } else {
    nextRefPlaceholder.value = null;
  }
});

const isDescendantOf = (recordId: number, ancestorId: number): boolean => {
  let current = recordId;
  while (current !== 0) {
    if (current === ancestorId) return true;
    const parent = recordsStore.recordMap[current];
    if (!parent) break;
    current = parent.ParentID ?? 0;
  }
  return false;
};

const moveUp = (): void => {
  if (recordsStore.currentRecord !== 0) {
    const currentRec = recordsStore.recordMap[recordsStore.currentRecord];
    if (currentRec) emit("moveConfirmed", currentRec.ParentID ?? 0);
  }
};

const formatOptionSegments = (
  recordId: number,
): { text: string; isRef: boolean }[] => {
  const tree: { text: string; isRef: boolean }[] = [];
  let target = recordId;
  while (target !== 0) {
    const elem = recordsStore.recordMap[target];
    if (!elem) {
      tree.push({ text: target.toString(), isRef: false });
      break;
    }
    if (elem.Title) {
      tree.push({ text: elem.Title, isRef: false });
    } else if (elem.ReferenceNumber) {
      tree.push({
        text: `#${elem.ReferenceNumber}`,
        isRef: true,
      });
    } else {
      tree.push({ text: target.toString(), isRef: false });
    }
    target = elem.ParentID ?? 0;
  }
  tree.push({ text: "World", isRef: false });
  tree.reverse();
  return tree;
};

type MoveCandidate = { record: BackendRecord; label: string; haystack: string };

// Built once per open dialog, not per keystroke: every card shares the store's
// search text, so per-card work here multiplies by the number of cards shown.
const moveCandidates = computed((): MoveCandidate[] => {
  if (!props.confirmMove) return [];
  const world: BackendRecord = {
    ID: 0,
    Title: "World",
    Description: "",
    Quantity: null,
    Artifacts: [],
    ParentID: 0,
    ReferenceNumber: null,
  };
  return [
    ...Object.values(recordsStore.recordMap).filter(
      (e) =>
        e.ID !== props.appRecord.ID &&
        !isDescendantOf(e.ID, props.appRecord.ID),
    ),
    world,
  ].map((record) => ({
    record,
    label: formatOptionSegments(record.ID)
      .map((s) => s.text)
      .join("/"),
    haystack: [
      record.Title,
      record.Description,
      record.ID,
      record.ReferenceNumber,
    ]
      .filter((v) => v != null)
      .join("\n")
      .toLowerCase(),
  }));
});

const filteredMoveRecords = computed((): MoveCandidate[] => {
  const term = recordsStore.moveSearchtext.toLowerCase().trim();
  if (!term) return moveCandidates.value;
  return moveCandidates.value.filter((c) => c.haystack.includes(term));
});

const currentLocationName = computed(() => {
  if (recordsStore.currentRecord === 0) return "World";
  return recordsStore.readname(recordsStore.currentRecord);
});

const isAtCurrentLocation = computed((): boolean => {
  if (props.appRecord.ParentID === undefined) return false;
  return props.appRecord.ParentID === recordsStore.currentRecord;
});

const handleMoveKeydown = (e: KeyboardEvent): void => {
  if (!props.confirmMove) return;
  const target = e.target as HTMLElement;

  // If focused on input/select, only handle Enter/Escape
  if (target.matches("input, select")) {
    if (e.key === "Escape") {
      e.preventDefault();
      e.stopImmediatePropagation();
      (target as HTMLElement).blur();
      return;
    } else if (e.key === "Enter") {
      e.preventDefault();
      e.stopImmediatePropagation();
      emit("moveConfirmed", moveTargetLocation.value);
      return;
    }
    // Block H and U shortcuts when typing in input
    if (e.key === "h" || e.key === "H" || e.key === "u" || e.key === "U") {
      return;
    }
  }

  // The dialog opens unfocused so H/U work at once; Tab enters the search.
  const overlay = moveSearchInputRef.value?.parentElement;
  if (e.key === "Tab" && !overlay?.contains(target)) {
    e.preventDefault();
    e.stopImmediatePropagation();
    moveSearchInputRef.value?.focus();
  } else if (e.key === "Enter" && !target.matches("button")) {
    e.preventDefault();
    e.stopImmediatePropagation();
    emit("moveConfirmed", moveTargetLocation.value);
  } else if (e.key === "h" || e.key === "H") {
    e.preventDefault();
    e.stopImmediatePropagation();
    emit("moveConfirmed", recordsStore.currentRecord);
  } else if (e.key === "u" || e.key === "U") {
    e.preventDefault();
    e.stopImmediatePropagation();
    moveUp();
  }
};

watch(
  () => props.confirmMove,
  (val) => {
    if (val) {
      const results = filteredMoveRecords.value;
      const hasSearch = recordsStore.moveSearchtext.trim() !== "";
      moveTargetLocation.value =
        hasSearch && results.length > 0
          ? (results[0]?.record.ID ?? 0)
          : recordsStore.currentRecord;
      window.addEventListener("keydown", handleMoveKeydown, true);
    } else {
      window.removeEventListener("keydown", handleMoveKeydown, true);
    }
  },
);

watch(filteredMoveRecords, (results) => {
  if (!props.confirmMove) return;
  if (results.some((r) => r.record.ID === moveTargetLocation.value)) return;
  const term = recordsStore.moveSearchtext.toLowerCase().trim();
  const byRef =
    term &&
    results.find((r) => r.record.ReferenceNumber?.toLowerCase() === term);
  const byId = term && results.find((r) => r.record.ID.toString() === term);
  moveTargetLocation.value = (byRef || byId || results[0])?.record.ID ?? 0;
});

watch(
  () => props.isSelected,
  (val) => {
    if (val)
      nextTick(() =>
        (cardEl.value as HTMLElement)?.scrollIntoView({
          behavior: "smooth",
          block: "nearest",
        }),
      );
  },
);

watch(
  () => props.startEdit,
  (val) => {
    if (val && !editMode.value) {
      handleEditToggle();
      emit("editStarted");
    }
  },
);

const handleEditKeydown = (e: KeyboardEvent): void => {
  if (cameraStore.opened) return;
  const target = e.target as HTMLElement;
  if (e.key === "Escape") {
    e.preventDefault();
    e.stopImmediatePropagation();
    if (target.matches("input, textarea")) {
      (target as HTMLElement).blur();
    } else {
      handleCancel();
    }
  } else if (e.key === "Enter" && !target.matches("textarea")) {
    e.preventDefault();
    e.stopImmediatePropagation();
    handleSave();
  } else if (
    (e.key === "p" || e.key === "P") &&
    !target.matches("input, textarea")
  ) {
    e.preventDefault();
    e.stopImmediatePropagation();
    cameraStore.open((files: File[]) =>
      files.forEach((f) => handleEditArtifact(f)),
    );
  }
};

watch(editMode, (val) => {
  if (val) {
    window.addEventListener("keydown", handleEditKeydown, true);
    nextTick(() => nameInputEl.value?.focus());
  } else {
    window.removeEventListener("keydown", handleEditKeydown, true);
    emit("editEnded");
  }
});

onUnmounted(() => {
  window.removeEventListener("keydown", handleEditKeydown, true);
  window.removeEventListener("keydown", handleMoveKeydown, true);
});

const handleUpdate = async (): Promise<void> => {
  const e = localRecord.value;
  try {
    await Promise.all(
      [...pendingDeletions.value].map((id) => api.deleteArtifact(id)),
    );
    const artifacts = (localRecord.value.Artifacts ?? [])
      .filter((a) => !pendingDeletions.value.has(a.ID))
      .map((a) => a.ID);
    await api.updateRecord(props.appRecord.ID, {
      Title: e.Title || null,
      ReferenceNumber: e.ReferenceNumber || null,
      Description: e.Description,
      Quantity: typeof e.Quantity === "number" ? e.Quantity : null,
      ParentID: e.ParentID || undefined,
      Artifacts: artifacts,
      ExcludeFromSuggestionSearch: e.ExcludeFromSuggestionSearch,
    });
    pendingDeletions.value = new Set();
    await recordsStore.reload();
    editMode.value = false;
    emit("recordUpdated", localRecord.value);
    toastsStore.add("Record updated", "info");
  } catch (error) {
    console.error("Failed to update record:", error);
    toastsStore.add("Failed to update record");
  }
};

const handleQuickCapture = async (): Promise<void> => {
  await new Promise<void>((resolve) => {
    cameraStore.open((files: File[]) => {
      handleQuickCaptureCallback(files);
      resolve();
    });
  });
};

const handleQuickCaptureCallback = async (files: File[]): Promise<void> => {
  if (files.length === 0 || !files[0]) return;
  try {
    const artifactId = await api.uploadArtifact(files[0]);
    const artifacts = [
      ...(props.appRecord.Artifacts ?? []).map((a) => a.ID),
      artifactId,
    ];
    await api.patchRecord(props.appRecord.ID, { Artifacts: artifacts });
    await recordsStore.reload();
    editMode.value = false;
    emit("recordUpdated", props.appRecord);
    toastsStore.add("Artifact captured and added", "info");
  } catch (error) {
    console.error("Failed to capture artifact:", error);
    toastsStore.add("Failed to capture artifact");
  }
};

const handleSearchByImage = async (): Promise<void> => {
  if (!props.appRecord.Artifacts?.length) return;
  try {
    await recordsStore.searchSimilarRecords(props.appRecord.ID);
    const n = recordsStore.apiSearchResults.length;
    if (n > 0) toastsStore.add(`Found ${n} similar record(s)`, "info");
    else if (recordsStore.apiSearchResultsPartial)
      toastsStore.add(
        "Photos are still being indexed; try again shortly",
        "info",
      );
    else toastsStore.add("No similar records found", "info");
  } catch (error) {
    console.error("Image search failed:", error);
    toastsStore.add("Failed to search for similar records");
  }
};

const handleQuickCaptureNewChild = async (): Promise<void> => {
  await new Promise<void>((resolve) => {
    cameraStore.open(async (files: File[]) => {
      if (!files[0]) {
        resolve();
        return;
      }
      try {
        const artifactId = await api.uploadArtifact(files[0]);
        await api.createRecord({
          ParentID: props.appRecord.ID,
          Artifacts: [artifactId],
        });
        await recordsStore.reload();
        toastsStore.add("Record created from photo");
      } catch {
        toastsStore.add("Failed to create record from photo");
      }
      resolve();
    });
  });
};

const handleEditToggle = (): void => {
  if (!editMode.value) {
    localRecord.value = {
      ...props.appRecord,
    };
  }
  editMode.value = !editMode.value;
};

const handleSave = async (): Promise<void> => {
  await handleUpdate();
};

const handleCancel = (): void => {
  localRecord.value = {
    ...props.appRecord,
  };
  pendingDeletions.value = new Set();
  editMode.value = false;
};

const toggleArtifactDeletion = (artifactId: number): void => {
  const next = new Set(pendingDeletions.value);
  if (next.has(artifactId)) {
    next.delete(artifactId);
  } else {
    next.add(artifactId);
  }
  pendingDeletions.value = next;
};

const images = computed(() => {
  const artifacts = editMode.value
    ? localRecord.value.Artifacts
    : props.appRecord.Artifacts;
  return (artifacts ?? []).map((a) => a.ID);
});

const pendingImages = ref<string[]>([]);

// --- Suggestions ---
type Suggestion = { name: string; description: string; quantity?: number };
const suggestion = ref<Suggestion | null>(null);
const suggestionLoading = ref(false);
const suggestionPending = ref(false);
const suggestionPanelOpen = ref(false);

const isDataless = computed(
  () =>
    !props.appRecord.Title &&
    !props.appRecord.Description &&
    !props.appRecord.ReferenceNumber &&
    !props.appRecord.ExcludeFromSuggestionSearch,
);

const placeholderSuggestion = ref<Suggestion | null>(null);
const placeholderPending = ref(false);

async function loadPlaceholderSuggestion(): Promise<void> {
  const artifactId = props.appRecord.Artifacts?.[0]?.ID;
  if (!artifactId || !isDataless.value) return;
  const s = await api.getArtifactSuggestion(artifactId);
  if (!s) return;
  if (s.status === "pending" || s.status === "stale") {
    placeholderPending.value = true;
  } else if (s.status === "ready" && s.name) {
    placeholderPending.value = false;
    placeholderSuggestion.value = s as Suggestion;
  } else {
    placeholderPending.value = false;
  }
}

watch(
  () => isDataless.value && !!props.appRecord.Artifacts?.length,
  (should) => {
    if (should && !placeholderSuggestion.value) loadPlaceholderSuggestion();
  },
  { immediate: true },
);

// Re-fetch when a suggestion job finishes for one of our artifacts.
function onSuggestionProgress(e: Event): void {
  const artifactId = props.appRecord.Artifacts?.[0]?.ID;
  if (!artifactId) return;
  if ((e as CustomEvent).detail?.artifactId === artifactId)
    loadPlaceholderSuggestion();
}

watch(placeholderPending, (pending) => {
  if (pending) {
    window.addEventListener("suggestion_progress", onSuggestionProgress);
  } else {
    window.removeEventListener("suggestion_progress", onSuggestionProgress);
  }
});

onUnmounted(() => {
  window.removeEventListener("suggestion_progress", onSuggestionProgress);
  window.removeEventListener("suggestion_progress", onSuggestionReadyForPanel);
});

// Path segments for search display — leaf node overridden with suggestion name when dataless.
const displayPathSegments = computed(() => {
  const segs = formatOptionSegments(props.appRecord.ID);
  if (isDataless.value && placeholderSuggestion.value && segs.length > 0) {
    const last = segs[segs.length - 1]!;
    if (!last.isRef) {
      return [
        ...segs.slice(0, -1),
        {
          text: placeholderSuggestion.value.name,
          isRef: false,
          isPlaceholder: true,
        },
      ];
    }
  }
  return segs.map((s) => ({ ...s, isPlaceholder: false }));
});

async function fetchSuggestion(): Promise<void> {
  const artifactId = props.appRecord.Artifacts?.[0]?.ID;
  if (!artifactId) return;
  suggestionLoading.value = true;
  suggestionPanelOpen.value = true;
  try {
    const s = await api.getArtifactSuggestion(artifactId);
    if (s?.status === "pending" || s?.status === "stale") {
      suggestion.value = null;
      suggestionPending.value = true;
    } else if (s?.status === "ready") {
      suggestion.value = s as unknown as Suggestion;
      suggestionPending.value = false;
    } else {
      suggestion.value = null;
      suggestionPending.value = false;
    }
  } catch {
    suggestion.value = null;
  } finally {
    suggestionLoading.value = false;
  }
}

function applySuggestionField(field: keyof Suggestion): void {
  if (!suggestion.value) return;
  if (field === "name") localRecord.value.Title = suggestion.value.name;
  else if (field === "description")
    localRecord.value.Description = suggestion.value.description;
  else if (field === "quantity" && suggestion.value.quantity != null)
    localRecord.value.Quantity = suggestion.value.quantity;
}

function applyAllSuggestions(): void {
  if (!suggestion.value) return;
  if (suggestion.value.name && !localRecord.value.Title)
    localRecord.value.Title = suggestion.value.name;
  if (suggestion.value.description && !localRecord.value.Description)
    localRecord.value.Description = suggestion.value.description;
  if (suggestion.value.quantity != null && localRecord.value.Quantity == null)
    localRecord.value.Quantity = suggestion.value.quantity;
  suggestionPanelOpen.value = false;
}

function onSuggestionReadyForPanel(e: Event): void {
  const artifactId = props.appRecord.Artifacts?.[0]?.ID;
  if (!artifactId) return;
  if ((e as CustomEvent).detail?.artifactId === artifactId) fetchSuggestion();
}

watch(suggestionPending, (pending) => {
  if (pending) {
    window.addEventListener("suggestion_progress", onSuggestionReadyForPanel);
  } else {
    window.removeEventListener(
      "suggestion_progress",
      onSuggestionReadyForPanel,
    );
  }
});

watch(editMode, (on) => {
  if (!on) {
    suggestion.value = null;
    suggestionPending.value = false;
    suggestionPanelOpen.value = false;
  }
});

const handleEditArtifact = async (file: File): Promise<void> => {
  const blobUrl = URL.createObjectURL(file);
  pendingImages.value = [...pendingImages.value, blobUrl];
  try {
    const artifactId = await api.uploadArtifact(file);
    const artifactIds = [
      ...(localRecord.value.Artifacts ?? []).map((a) => a.ID),
      artifactId,
    ];
    localRecord.value = {
      ...localRecord.value,
      Artifacts: [...(localRecord.value.Artifacts ?? []), { ID: artifactId }],
    };
    await api.patchRecord(props.appRecord.ID, { Artifacts: artifactIds });
    await recordsStore.reload();
    emit("recordUpdated", localRecord.value);
    toastsStore.add("Artifact uploaded", "info");
  } catch (error) {
    console.error("Failed to upload artifact:", error);
    toastsStore.add("Failed to upload artifact");
  } finally {
    pendingImages.value = pendingImages.value.filter((u) => u !== blobUrl);
    URL.revokeObjectURL(blobUrl);
  }
};

// Keyboard focus only: selecting clears a pending delete confirmation, which
// on mouse focus would unmount the confirm button before its click lands.
const handleFocusIn = (e: FocusEvent): void => {
  if (props.isSelected) return;
  if ((e.target as HTMLElement).matches(":focus-visible")) emit("select");
};

defineExpose({ cardEl });
</script>

<template>
  <figure
    ref="cardEl"
    :draggable="isDraggable"
    class="xs:w-full relative flex h-full min-h-48 w-sm cursor-default flex-col rounded-xl bg-white shadow-md transition-opacity dark:bg-gray-800"
    :class="[
      isSelected
        ? 'ring-2 shadow-blue-200 ring-blue-500 dark:shadow-blue-900'
        : isDragOver
          ? draggingChildId !== null && !isDragOverChildren
            ? 'bg-blue-50/50 ring-2 shadow-blue-100 ring-blue-400 dark:bg-blue-900/10 dark:shadow-blue-900/30'
            : childDragReadyId !== null
              ? 'bg-green-50/50 ring-2 ring-green-300 dark:bg-green-900/10 dark:ring-green-800'
              : 'bg-green-50 ring-2 shadow-green-200 ring-green-500 dark:bg-green-900/20 dark:shadow-green-900'
          : 'ring-1 ring-gray-500/25 hover:shadow-lg hover:ring-gray-500/50',
      isDragging ? 'opacity-40' : '',
    ]"
    @click="emit('select')"
    @focusin="handleFocusIn"
    @pointerdown="handlePointerDown"
    @pointerup="handlePointerUp"
    @dragstart="handleDragStart"
    @dragend="handleDragEnd"
    @dragover="handleDragOver"
    @dragleave="handleDragLeave"
    @drop="handleDrop"
  >
    <!-- Delete confirmation overlay -->
    <div
      v-if="confirmDelete"
      class="absolute inset-0 z-10 flex flex-col items-center justify-center gap-3 rounded-xl bg-white/90 backdrop-blur-sm dark:bg-gray-800/90"
      @click.stop
    >
      <p class="text-lg font-semibold text-red-600 dark:text-red-400">
        {{
          appRecord.Title || appRecord.ReferenceNumber
            ? `Delete "${appRecord.Title || `#${appRecord.ReferenceNumber}`}"?`
            : "Delete?"
        }}
      </p>
      <div class="flex gap-3">
        <button
          @click.stop="emit('deleteConfirmed')"
          class="relative h-9 rounded-full bg-red-500 px-4 text-sm text-white shadow hover:bg-red-600"
        >
          Delete
          <KbdHint contents="Enter" :show="showHint && isSelected" />
        </button>
        <button
          @click.stop="emit('deleteCancelled')"
          class="relative h-9 rounded-full bg-gray-200 px-4 text-sm shadow hover:bg-gray-300 dark:bg-gray-700 dark:hover:bg-gray-600"
        >
          Cancel
          <KbdHint contents="Esc" :show="showHint && isSelected" />
        </button>
      </div>
    </div>
    <!-- Move confirmation overlay -->
    <div
      v-if="confirmMove"
      class="absolute inset-0 z-10 flex flex-col gap-2 rounded-xl bg-white/95 p-4 backdrop-blur-sm dark:bg-gray-800/95"
      @click.stop
    >
      <p class="text-sm font-semibold text-gray-700 dark:text-gray-300">
        {{
          appRecord.Title || appRecord.ReferenceNumber
            ? `Move "${appRecord.Title || `#${appRecord.ReferenceNumber}`}" to:`
            : "Move to:"
        }}
      </p>
      <input
        ref="moveSearchInputRef"
        v-model="recordsStore.moveSearchtext"
        type="search"
        placeholder="Search locations..."
        class="w-full rounded-full bg-white px-3 py-1.5 text-sm ring-1 dark:bg-gray-900"
        @click.stop
      />
      <select
        v-model="moveTargetLocation"
        class="min-h-0 w-full flex-1 rounded-lg bg-white px-2 py-1 text-sm ring-1 dark:bg-gray-900"
        size="4"
        @click.stop
      >
        <option
          v-for="loc in filteredMoveRecords"
          :key="loc.record.ID"
          :value="loc.record.ID"
        >
          {{ loc.label }}
        </option>
      </select>
      <div class="flex flex-wrap items-center gap-2">
        <button
          @click.stop="emit('moveConfirmed', moveTargetLocation)"
          class="relative m-0 flex h-10 w-10 items-center justify-center rounded-full bg-blue-500 p-0 text-white shadow hover:bg-blue-600 active:shadow-lg"
          title="Move"
        >
          <CheckIcon :size="20" />
          <KbdHint contents="Enter" :show="showHint && isSelected" />
        </button>
        <button
          v-if="!isAtCurrentLocation"
          @click.stop="emit('moveConfirmed', recordsStore.currentRecord)"
          class="relative h-10 rounded-full bg-purple-500 px-3 text-sm text-white shadow hover:bg-purple-600"
        >
          To {{ currentLocationName }}
          <KbdHint contents="H" :show="showHint && isSelected" />
        </button>
        <button
          v-if="appRecord.ID !== 0 && recordsStore.currentRecord !== 0"
          @click.stop="moveUp()"
          class="relative m-0 flex h-10 w-10 items-center justify-center rounded-full bg-orange-500 p-0 text-white shadow hover:bg-orange-600 active:shadow-lg"
          title="Move to parent"
        >
          <ArrowUpIcon :size="20" />
          <KbdHint contents="U" :show="showHint && isSelected" />
        </button>
        <button
          @click.stop="emit('moveCancelled')"
          class="relative m-0 flex h-10 w-10 items-center justify-center rounded-full bg-red-500 p-0 text-white shadow hover:bg-red-600 active:shadow-lg"
          title="Cancel"
        >
          <CloseIcon :size="20" />
          <KbdHint contents="Esc" :show="showHint && isSelected" />
        </button>
      </div>
    </div>
    <!-- Match badges -->
    <div class="absolute top-2 right-2 flex items-center gap-1">
      <div
        v-if="recordsStore.apiSearchScores[appRecord.ID]?.text != null"
        class="cursor-default rounded bg-gray-100 px-1 text-xs text-gray-400 dark:bg-gray-700"
        :title="`Text search: ${(recordsStore.apiSearchScores[appRecord.ID]!.text! * 100).toFixed(1)}%`"
      >
        {{
          Math.round(recordsStore.apiSearchScores[appRecord.ID]!.text! * 100)
        }}%T
      </div>
      <div
        v-if="
          recordsStore.apiSearchScores[appRecord.ID]?.image != null &&
          recordsStore.apiSearchScores[appRecord.ID]!.image! > 0
        "
        class="cursor-default rounded bg-gray-100 px-1 text-xs text-gray-400 dark:bg-gray-700"
        :title="`Image search: ${(recordsStore.apiSearchScores[appRecord.ID]!.image! * 100).toFixed(1)}%`"
      >
        {{
          Math.round(recordsStore.apiSearchScores[appRecord.ID]!.image! * 100)
        }}%I
      </div>
      <div
        v-if="
          recordsStore.apiSearchScores[appRecord.ID]?.suggestion != null &&
          recordsStore.apiSearchScores[appRecord.ID]!.suggestion! > 0
        "
        class="cursor-default rounded bg-purple-100 px-1 text-xs text-purple-500 dark:bg-purple-900/40 dark:text-purple-400"
        :title="`Suggestion search: ${(recordsStore.apiSearchScores[appRecord.ID]!.suggestion! * 100).toFixed(1)}%`"
      >
        {{
          Math.round(
            recordsStore.apiSearchScores[appRecord.ID]!.suggestion! * 100,
          )
        }}%S
      </div>
    </div>

    <!-- Content -->
    <div class="flex flex-auto flex-col p-4">
      <!-- Title -->
      <div v-if="!editMode">
        <div
          class="list-reset mb-2 flex cursor-pointer items-baseline space-x-3"
          @click.stop="recordsStore.setCurrentRecord(appRecord.ID)"
        >
          <div class="text-xl font-bold" :title="`ID: ${appRecord.ID}`">
            <template v-if="recordsStore.searchtext.trim()">
              <template v-for="(seg, i) in displayPathSegments" :key="i"
                ><span v-if="i > 0">/</span
                ><span
                  :class="
                    seg.isRef
                      ? 'font-mono text-blue-600 dark:text-blue-400'
                      : 'isPlaceholder' in seg && seg.isPlaceholder
                        ? 'text-gray-300 italic dark:text-gray-600'
                        : ''
                  "
                  >{{ seg.text }}</span
                ></template
              >
            </template>
            <template v-else>
              <span
                v-if="
                  appRecord.Title &&
                  appRecord.Title !== appRecord.ReferenceNumber
                "
                class="inline-flex items-baseline gap-1"
              >
                <span>{{
                  appRecord.Quantity
                    ? `${appRecord.Title} (x${appRecord.Quantity})`
                    : appRecord.Title
                }}</span>
              </span>
              <span
                v-else-if="placeholderSuggestion"
                class="font-normal text-gray-300 italic dark:text-gray-600"
                :title="`AI suggestion: ${placeholderSuggestion.name}`"
                >{{ placeholderSuggestion.name }}</span
              >
              <span
                v-else-if="placeholderPending"
                class="animate-pulse font-normal text-gray-300 italic dark:text-gray-600"
                title="AI suggestion generating…"
                >Generating…</span
              >
              <span v-else class="font-normal text-gray-400 dark:text-gray-500"
                >({{ appRecord.ID }})</span
              >
            </template>
          </div>
          <div
            v-if="!recordsStore.searchtext.trim() && appRecord.ReferenceNumber"
            class="font-mono text-xl text-blue-600 dark:text-blue-400"
          >
            #{{ appRecord.ReferenceNumber }}
          </div>
          <span
            v-if="
              /^\d+$/.test(appRecord.Title as string) &&
              ((appRecord.ReferenceNumber &&
                appRecord.Title !== appRecord.ReferenceNumber) ||
                (!appRecord.ReferenceNumber &&
                  parseInt(appRecord.Title as string, 10) !== appRecord.ID))
            "
            class="relative flex"
          >
            <AlertIcon
              class="self-center text-yellow-500"
              :size="18"
              title="Name mismatch"
            />
            <KbdHint
              :contents="
                appRecord.ReferenceNumber &&
                appRecord.Title !== appRecord.ReferenceNumber
                  ? 'Name/Ref'
                  : appRecord.Title &&
                      parseInt(appRecord.Title, 10) !== appRecord.ID
                    ? 'Name/ID'
                    : ''
              "
              :show="showHint"
              :inline="true"
            />
          </span>
        </div>
      </div>

      <!-- Edit mode title -->
      <div v-else>
        <div class="list-reset mb-2 flex flex-auto items-baseline space-x-2">
          <input
            ref="nameInputEl"
            type="text"
            v-model="localRecord.Title"
            class="min-w-0 rounded-sm bg-white ring-1 dark:bg-gray-900"
            placeholder="Name"
          />
          <AlertIcon
            v-if="!localRecord.ReferenceNumber && nameIsWrongNumber"
            class="shrink-0 self-center text-yellow-500"
            :size="20"
            :title="
              nameRefMismatch
                ? 'Name and reference number don\'t match'
                : 'Name is a number that doesn\'t match this record\'s ID'
            "
          />
          <input
            type="text"
            v-model="localRecord.ReferenceNumber"
            class="w-16 rounded-sm bg-white font-mono ring-1 dark:bg-gray-900"
            :placeholder="nextRefPlaceholder ?? 'Ref#'"
            @keydown.tab.exact="completeRef"
          />
          <button
            v-if="readyRef"
            type="button"
            class="shrink-0 cursor-pointer rounded-sm px-2 text-sm ring-1 hover:bg-gray-200 dark:hover:bg-gray-700"
            title="Tab"
            @mousedown.prevent
            @click="completeRef"
          >
            Use {{ readyRef }}
          </button>
          <span v-if="refTaken || nameRefMismatch" class="relative flex">
            <AlertIcon
              class="shrink-0 self-center text-yellow-500"
              :size="20"
              :title="
                nameRefMismatch
                  ? 'Name and reference number don\'t match'
                  : 'Reference number already in use'
              "
            />
            <KbdHint contents="Name/Ref" :show="showHint" :inline="true" />
          </span>
          <input
            type="number"
            min="0"
            v-model.number="localRecord.Quantity"
            class="w-10 rounded-sm bg-white ring-1 dark:bg-gray-900"
            placeholder="Qty"
          />
        </div>
      </div>

      <!-- Description -->
      <div v-if="!editMode && appRecord.Description">
        <p class="text-gray-600 dark:text-gray-400">
          {{ appRecord.Description }}
        </p>
      </div>
      <div
        v-else-if="
          !editMode && isDataless && placeholderSuggestion?.description
        "
      >
        <p
          class="text-gray-300 italic dark:text-gray-600"
          :title="`AI suggestion: ${placeholderSuggestion.description}`"
        >
          {{ placeholderSuggestion.description }}
        </p>
      </div>
      <div v-else-if="editMode">
        <textarea
          v-model="localRecord.Description"
          class="w-full rounded-sm bg-white ring-1 dark:bg-gray-900"
          rows="3"
          placeholder="Description"
        ></textarea>
      </div>

      <!-- Suggestion search toggle -->
      <div v-if="editMode" class="mt-1 flex items-center gap-2">
        <input
          :id="`excl-sug-${appRecord.ID}`"
          type="checkbox"
          v-model="localRecord.ExcludeFromSuggestionSearch"
          class="h-3.5 w-3.5 rounded border-gray-300 text-purple-600"
          @click.stop
        />
        <label
          :for="`excl-sug-${appRecord.ID}`"
          class="text-xs text-gray-500 dark:text-gray-400"
          @click.stop
          >Exclude from AI suggestion search</label
        >
      </div>

      <!-- Suggestion panel -->
      <div
        v-if="editMode && suggestionPanelOpen"
        class="mt-2 rounded-lg border border-purple-200 bg-purple-50 p-3 text-sm dark:border-purple-800 dark:bg-purple-900/20"
        @click.stop
      >
        <div class="mb-2 flex items-center justify-between">
          <span
            class="text-xs font-semibold text-purple-700 dark:text-purple-300"
            >AI Suggestions</span
          >
          <button
            type="button"
            @click.stop="suggestionPanelOpen = false"
            class="text-purple-400 hover:text-purple-600 dark:hover:text-purple-200"
          >
            <CloseIcon :size="16" />
          </button>
        </div>

        <div v-if="suggestionLoading" class="text-xs text-purple-500">
          Loading…
        </div>
        <div
          v-else-if="suggestionPending"
          class="flex items-center gap-2 text-xs text-purple-400"
        >
          <span class="animate-pulse">⬤</span>
          Generating — will update when ready.
        </div>
        <div v-else-if="!suggestion" class="text-xs text-purple-500">
          No suggestion available.
        </div>
        <template v-else>
          <div class="flex flex-col gap-2">
            <!-- Name -->
            <div class="flex items-start gap-2">
              <span class="w-14 shrink-0 text-xs text-gray-500">Name</span>
              <div
                class="flex flex-1 items-start gap-1 overflow-hidden text-xs"
              >
                <span class="truncate text-gray-400 line-through">{{
                  localRecord.Title || "—"
                }}</span>
                <span class="shrink-0 text-purple-400">→</span>
                <span class="font-medium text-gray-700 dark:text-gray-200">{{
                  suggestion.name || "—"
                }}</span>
              </div>
              <button
                type="button"
                @click.stop="applySuggestionField('name')"
                class="shrink-0 rounded px-1.5 py-0.5 text-xs text-purple-600 ring-1 ring-purple-300 hover:bg-purple-100 dark:hover:bg-purple-900"
              >
                Apply
              </button>
            </div>
            <!-- Description -->
            <div class="flex items-start gap-2">
              <span class="w-14 shrink-0 text-xs text-gray-500">Desc</span>
              <div class="flex flex-1 flex-col gap-0.5 overflow-hidden text-xs">
                <span class="truncate text-gray-400 line-through">{{
                  localRecord.Description || "—"
                }}</span>
                <span class="font-medium text-gray-700 dark:text-gray-200">{{
                  suggestion.description || "—"
                }}</span>
              </div>
              <button
                type="button"
                @click.stop="applySuggestionField('description')"
                class="shrink-0 rounded px-1.5 py-0.5 text-xs text-purple-600 ring-1 ring-purple-300 hover:bg-purple-100 dark:hover:bg-purple-900"
              >
                Apply
              </button>
            </div>
            <!-- Quantity -->
            <div
              v-if="suggestion.quantity != null"
              class="flex items-center gap-2"
            >
              <span class="w-14 shrink-0 text-xs text-gray-500">Qty</span>
              <div class="flex flex-1 items-center gap-1 text-xs">
                <span class="text-gray-400 line-through">{{
                  localRecord.Quantity ?? "—"
                }}</span>
                <span class="shrink-0 text-purple-400">→</span>
                <span class="font-medium text-gray-700 dark:text-gray-200">{{
                  suggestion.quantity
                }}</span>
              </div>
              <button
                type="button"
                @click.stop="applySuggestionField('quantity')"
                class="shrink-0 rounded px-1.5 py-0.5 text-xs text-purple-600 ring-1 ring-purple-300 hover:bg-purple-100 dark:hover:bg-purple-900"
              >
                Apply
              </button>
            </div>
          </div>
          <button
            type="button"
            @click.stop="applyAllSuggestions"
            class="mt-2 w-full rounded bg-purple-600 py-1 text-xs font-medium text-white hover:bg-purple-700"
          >
            Apply empty fields
          </button>
        </template>
      </div>

      <!-- Children -->
      <div v-if="!editMode && recordsStore.hasChildren(appRecord.ID)">
        <p class="mb-2 font-semibold">Contains:</p>
        <div
          class="flex max-h-32 flex-wrap gap-2 overflow-hidden rounded-md p-2 shadow-md ring-1 ring-gray-500/10 hover:overflow-y-auto hover:shadow-lg hover:ring-gray-500/25"
          style="scrollbar-gutter: stable"
          @dragenter="isDragOverChildren = true"
          @dragleave="
            (e) => {
              if (
                !(e.currentTarget as HTMLElement).contains(
                  e.relatedTarget as Node,
                )
              )
                isDragOverChildren = false;
            }
          "
        >
          <div
            v-for="childId in recordsStore.listChildLocations(appRecord.ID)"
            :key="childId"
            draggable="true"
            :class="[
              'cursor-pointer rounded bg-gray-50 p-1 ring-1 transition-colors active:shadow-md dark:bg-gray-800',
              childDragReadyId === childId
                ? 'bg-green-50 shadow ring-2 shadow-green-200 ring-green-500 dark:bg-green-900/20 dark:shadow-green-900'
                : 'ring-gray-200 hover:bg-gray-100 hover:shadow-sm hover:ring-blue-500/75 dark:ring-slate-500 dark:hover:bg-gray-700',
              draggingChildId === childId ? 'opacity-40' : '',
            ]"
            @click.stop="recordsStore.setCurrentRecord(childId)"
            @dragstart="handleChildDragStart($event, childId)"
            @dragend="handleChildDragEnd"
            @dragover="handleChildDragOver($event, childId)"
            @dragleave="handleChildDragLeave"
            @drop="handleChildDrop($event, childId)"
          >
            <template v-if="recordsStore.recordMap[childId]?.ReferenceNumber">
              <span class="font-mono text-blue-600 dark:text-blue-400"
                >#{{ recordsStore.recordMap[childId]!.ReferenceNumber }}</span
              >
            </template>
            <template v-else-if="recordsStore.recordMap[childId]?.Title">{{
              recordsStore.recordMap[childId]!.Title
            }}</template>
            <span v-else class="font-normal text-gray-400 dark:text-gray-500"
              >({{ childId }})</span
            >
          </div>
        </div>
      </div>
    </div>

    <!-- Action buttons -->
    <div class="flex flex-wrap gap-2 p-4">
      <template v-if="!editMode">
        <button
          @click.stop="emit('requestDelete')"
          class="relative m-0 flex h-10 w-10 items-center justify-center rounded-full bg-red-500 p-0 text-white shadow hover:bg-red-600 active:shadow-lg"
          title="Delete record"
        >
          <TrashCanIcon :size="20" />
          <KbdHint contents="Del" :show="showHint && isSelected" />
        </button>

        <button
          @click.stop="emit('requestMove', appRecord.ID)"
          class="relative m-0 flex h-10 w-10 items-center justify-center rounded-full bg-blue-500 p-0 text-white shadow hover:bg-blue-600 active:shadow-lg"
          title="Move record"
        >
          <FolderMoveIcon :size="20" />
          <KbdHint contents="M" :show="showHint && isSelected" />
        </button>

        <button
          @click.stop="handleEditToggle"
          class="relative m-0 flex h-10 w-10 items-center justify-center rounded-full bg-blue-500 p-0 text-white shadow hover:bg-blue-600 active:shadow-lg"
          title="Edit record"
        >
          <PencilIcon :size="20" />
          <KbdHint contents="Enter" :show="showHint && isSelected" />
        </button>

        <button
          @click.stop="handleQuickCapture"
          class="relative m-0 flex h-10 w-10 items-center justify-center rounded-full bg-blue-500 p-0 text-white shadow hover:bg-blue-600 active:shadow-lg"
          title="Quick capture (add photo to this record)"
        >
          <CameraIcon :size="20" />
          <KbdHint contents="P" :show="showHint && isSelected" />
        </button>

        <button
          @click.stop="handleQuickCaptureNewChild"
          class="relative m-0 flex h-10 w-10 items-center justify-center rounded-full bg-blue-500 p-0 text-white shadow hover:bg-blue-600 active:shadow-lg"
          title="Quick capture new child record"
        >
          <CameraPlusIcon :size="20" />
          <kbdHint contents="⇧C" :show="showHint && isSelected" />
        </button>

        <button
          @click.stop="handleSearchByImage"
          v-if="appRecord.Artifacts && appRecord.Artifacts.length > 0"
          class="relative m-0 flex h-10 w-10 items-center justify-center rounded-full bg-purple-500 p-0 text-white shadow hover:bg-purple-600 active:shadow-lg"
          title="Search for similar records"
        >
          <ImageSearchIcon :size="20" />
          <kbdHint contents="⇧S" :show="showHint && isSelected" />
        </button>

        <button
          @click.stop="emit('createChild', appRecord.ID)"
          class="relative m-0 flex h-10 w-10 items-center justify-center rounded-full bg-blue-500 p-0 text-white shadow hover:bg-blue-600 active:shadow-lg"
          title="New record as child"
        >
          <PlusIcon :size="20" />
          <kbdHint contents="⇧N" :show="showHint && isSelected" />
        </button>
      </template>

      <template v-else>
        <button
          @click.stop="handleSave"
          class="relative m-0 flex h-10 w-10 items-center justify-center rounded-full bg-blue-500 p-0 text-white shadow hover:bg-blue-600 active:shadow-lg"
          title="Save"
        >
          <CheckIcon :size="20" />
          <KbdHint contents="Enter" :show="showHint" />
        </button>

        <button
          @click.stop="handleCancel"
          class="relative m-0 flex h-10 w-10 items-center justify-center rounded-full bg-red-500 p-0 text-white shadow hover:bg-red-600 active:shadow-lg"
          title="Cancel"
        >
          <CloseIcon :size="20" />
          <KbdHint contents="Esc" :show="showHint" />
        </button>

        <button
          @click.stop="
            cameraStore.open((files: File[]) =>
              files.forEach((f) => handleEditArtifact(f)),
            )
          "
          class="relative m-0 flex h-10 w-10 items-center justify-center rounded-full bg-blue-500 p-0 text-white shadow hover:bg-blue-600 active:shadow-lg"
          title="Capture artifact"
        >
          <CameraIcon :size="20" />
          <KbdHint contents="P" :show="showHint" />
        </button>

        <button
          v-if="appRecord.Artifacts && appRecord.Artifacts.length > 0"
          @click.stop="fetchSuggestion"
          :disabled="suggestionLoading"
          class="relative m-0 flex h-10 w-10 items-center justify-center rounded-full bg-purple-500 p-0 text-white shadow hover:bg-purple-600 active:shadow-lg disabled:opacity-50"
          title="Show AI suggestions"
        >
          <BrainIcon :size="20" />
        </button>
      </template>
    </div>

    <!-- Images -->
    <div class="flex w-full flex-row justify-center">
      <template v-if="!editMode && images.length > 0">
        <template v-for="n in images" :key="n">
          <ArtifactImage
            class="h-56 w-full flex-1 rounded-xl object-cover"
            :artifact-id="n"
            :alt="`Artifact ${n}`"
          />
        </template>
      </template>

      <template
        v-else-if="editMode && (images.length > 0 || pendingImages.length > 0)"
      >
        <template v-for="url in pendingImages" :key="url">
          <div class="relative flex-1">
            <img
              :src="url"
              class="h-56 w-full rounded-xl object-cover opacity-60"
              alt="Uploading…"
            />
          </div>
        </template>
        <template v-for="n in images" :key="n">
          <div class="relative flex-1">
            <ArtifactImage
              class="h-56 w-full rounded-xl object-cover transition-opacity"
              :class="pendingDeletions.has(n) ? 'opacity-30' : 'opacity-100'"
              :artifact-id="n"
              :alt="`Artifact ${n}`"
            />
            <button
              type="button"
              @click.stop="toggleArtifactDeletion(n)"
              class="absolute top-1 right-1 flex h-6 w-6 items-center justify-center rounded-full text-sm leading-none text-white transition-colors"
              :class="
                pendingDeletions.has(n)
                  ? 'bg-gray-400 hover:bg-gray-500'
                  : 'bg-red-500 hover:bg-red-600'
              "
              :title="
                pendingDeletions.has(n) ? 'Undo removal' : 'Remove artifact'
              "
            >
              <CloseIcon :size="16" />
            </button>
          </div>
        </template>
      </template>
    </div>
  </figure>
</template>
