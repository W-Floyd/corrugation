import { defineStore } from "pinia";
import { ref, computed, watch } from "vue";
import type { BackendRecord } from "@/api/types";
import { api } from "@/api";
import { useToastsStore } from "@/stores/toasts";

export const useRecordsStore = defineStore("records", () => {
  const currentRecord = ref<number>(0);

  // All records fetched globally — kept in sync via WebSocket
  const allRecords = ref<BackendRecord[]>([]);

  const locationtree = ref<number[]>([0]);

  const searchtextpredebounce = ref("");
  const searchtext = ref("");
  const moveSearchtext = ref("");
  const selectedRecordId = ref<number | null>(null);
  const filterworld = ref(false);
  const searching = ref(false);
  const searchImage = ref(true);
  const searchTextEmbedded = ref(true);
  const searchTextSubstring = ref(true);
  const searchSuggested = ref(true);
  const suggestionProgressTick = ref(0);
  const lastOllamaPullEvent = ref<{
    model: string;
    success: boolean;
  } | null>(null);
  const apiSearchResults = ref<BackendRecord[]>([]);
  const apiSearchResultsPartial = ref<boolean>(false);
  const apiSearchScores = ref<
    Record<number, { image?: number; text?: number; suggestion?: number }>
  >({});
  const filterToMissingImage = ref(false);
  const filterToOnlyImage = ref(false);

  const isLoading = ref(true);

  // Search embedding progress tracking
  const searchProgress = ref<{
    record: {
      complete: number[];
      pending: number[];
    };
    artifact: {
      complete: number[];
      pending: number[];
    };
  } | null>(null);

  // Incremented on every embedding_progress WebSocket message — watch this to react to job updates
  const embeddingProgressTick = ref(0);

  let ws: WebSocket | null = null;
  let offlineToastId: number | null = null;

  // All records indexed by ID
  const recordById = computed<Record<number, BackendRecord>>(() => {
    const m: Record<number, BackendRecord> = {};
    for (const r of allRecords.value) m[r.ID] = r;
    return m;
  });

  const recordMap = computed<Record<number, BackendRecord>>(() => {
    const m: Record<number, BackendRecord> = {};
    for (const r of allRecords.value) m[r.ID] = r;
    return m;
  });

  const nameMap = computed<Record<number, string>>(() => {
    const m: Record<number, string> = { 0: "World" };
    for (const r of allRecords.value) {
      m[r.ID] = r.ReferenceNumber ?? r.Title ?? String(r.ID);
    }
    return m;
  });

  // Derived from allRecords — no extra fetch needed
  function buildLocationTree(recordId: number): number[] {
    if (recordId === 0) return [0];
    const tree: number[] = [];
    let cur: number | undefined = recordId;
    while (cur !== undefined && cur !== 0) {
      tree.push(cur);
      cur = recordById.value[cur]?.ParentID ?? undefined;
    }
    tree.push(0);
    tree.reverse();
    return tree;
  }

  // Overlapping reloads (WS events plus a caller's own await) can resolve out of order;
  // only the newest applies, and superseded callers wait for it.
  let reloadSeq = 0;
  let latestReload: Promise<void> = Promise.resolve();
  function reload(): Promise<void> {
    const seq = ++reloadSeq;
    latestReload = fetchAllRecords(seq);
    return latestReload;
  }

  async function fetchAllRecords(seq: number): Promise<void> {
    try {
      const records = await api.getRecords(0, { global: true });
      if (seq !== reloadSeq) return latestReload;
      allRecords.value = records;
      locationtree.value = buildLocationTree(currentRecord.value);
      isLoading.value = false;
      const existingIds = new Set(allRecords.value.map((r) => r.ID));
      apiSearchResults.value = apiSearchResults.value.filter((e) =>
        existingIds.has(e.ID),
      );
    } catch (e) {
      if (e instanceof Error && e.message === "Unauthorized") return;
      console.error("reload failed:", e);
    }
  }

  type PartialScope = {
    scopeId: number | undefined;
    searchImage: boolean;
    searchTextEmbedded: boolean;
  };
  let progressToastId: number | null = null;

  function clearProgressToast(): void {
    if (progressToastId !== null) {
      useToastsStore().remove(progressToastId);
      progressToastId = null;
    }
  }

  async function fetchAndUpdateProgress(scope: PartialScope): Promise<void> {
    try {
      const progress = await api.getSearchEmbeddingProgress({
        id: scope.scopeId,
        global: scope.scopeId == null,
        childrenDepth: scope.scopeId != null ? -1 : undefined,
        searchImage: scope.searchImage,
        searchTextEmbedded: scope.searchTextEmbedded,
      });
      // Skip if search already complete
      if (
        progress.record?.pending.length === 0 &&
        progress.artifact?.pending.length === 0
      ) {
        // Don't recreate toast - just exit
        if (DEBUG)
          console.log("[records] embedding already complete, skipping update");
        return;
      }
      // Skip if toast already finalized
      if (progressToastId === null) {
        if (DEBUG)
          console.log("[records] progressToastId null, creating toast");
        progressToastId = useToastsStore().add(
          "Indexing embeddings...",
          "warn",
          true,
        );
      }
      if (DEBUG)
        console.log("[records] getSearchEmbeddingProgress result:", progress);
      searchProgress.value = progress;
      if (
        progress.record?.pending.length === 0 &&
        progress.artifact?.pending.length === 0
      ) {
        useToastsStore().update(
          progressToastId,
          "Embeddings ready — re-run search for complete results",
          "info",
        );
        useToastsStore().finalize(progressToastId);
        progressToastId = null;
      }
    } catch {
      // ignore — will retry on next embedding_progress message
    }
  }

  function connectWS(): void {
    const protocol = location.protocol === "https:" ? "wss" : "ws";
    const token = localStorage.getItem("auth_token");
    const url = `${protocol}://${location.host}/ws${token ? `?token=${encodeURIComponent(token)}` : ""}`;
    if (DEBUG) console.log("[records] connectWS", url);
    ws = new WebSocket(url);
    ws.onopen = () => {
      reload();
    };
    ws.onmessage = async (e) => {
      if (typeof e.data !== "string") {
        reload();
        return;
      }
      if (e.data.startsWith("suggestion_progress:")) {
        // suggestion_progress:{jobID}:artifact:{artifactID}, or record:{recordID}
        const parts = e.data.split(":");
        const artifactId =
          parts[2] === "artifact" && parts[3] ? parseInt(parts[3], 10) : null;
        if (artifactId) {
          window.dispatchEvent(
            new CustomEvent("suggestion_progress", {
              detail: { artifactId },
            }),
          );
        }
        suggestionProgressTick.value++;
      } else if (e.data.startsWith("embedding_progress")) {
        embeddingProgressTick.value++;
        updateEmbeddingProgressForSearch(e.data);
      } else if (e.data === "embedding_server_offline") {
        if (offlineToastId === null) {
          offlineToastId = useToastsStore().add(
            "Embedding server is offline — indexing will resume automatically",
            "warn",
            true,
          );
        }
      } else if (e.data.startsWith("ollama_pull_complete:")) {
        const model = e.data.slice("ollama_pull_complete:".length);
        lastOllamaPullEvent.value = { model, success: true };
      } else if (e.data.startsWith("ollama_pull_failed:")) {
        const model = e.data.slice("ollama_pull_failed:".length);
        lastOllamaPullEvent.value = { model, success: false };
      } else if (e.data === "embedding_server_online") {
        if (offlineToastId !== null) {
          useToastsStore().remove(offlineToastId);
          offlineToastId = null;
          useToastsStore().add("Embedding server is online", "success");
        }
      } else if (e.data === "update") {
        reload();
      }
    };

    ws.onclose = () => {
      setTimeout(() => connectWS(), 3000);
    };
  }

  // embedding_progress:{jobID}:{jobType}:{targetID}
  function parseEmbeddingProgressMessage(
    msg: string,
  ): { jobID: number; jobType: string; targetID: number } | null {
    const [, jobIDStr, jobType, targetIDStr] = msg.split(":");
    if (!jobIDStr || !jobType || !targetIDStr) return null;
    return {
      jobID: parseInt(jobIDStr, 10),
      jobType,
      targetID: parseInt(targetIDStr, 10),
    };
  }

  function updateEmbeddingProgressForSearch(fullMessage: string): void {
    if (!searchProgress.value) return;
    const parsed = parseEmbeddingProgressMessage(fullMessage);
    if (!parsed) return;
    const { jobType, targetID: id } = parsed;
    if (jobType !== "record" && jobType !== "artifact") return;
    const progressObj = searchProgress.value[jobType as "record" | "artifact"];
    if (!progressObj) return;
    const arr = progressObj.pending;
    if (!arr.length) return;

    if (arr.includes(id)) {
      arr.splice(arr.indexOf(id), 1);
      progressObj.complete.push(id);
    } else {
      arr.push(id);
    }
    searchProgress.value = { ...searchProgress.value, [jobType]: progressObj };
  }

  async function setCurrentRecord(
    recordId: number,
    { replace = false } = {},
  ): Promise<void> {
    if (isNaN(recordId)) recordId = 0;
    currentRecord.value = recordId;
    locationtree.value = buildLocationTree(recordId);
    import("../router").then(({ default: router }) => {
      const query = recordId === 0 ? {} : { r: recordId };
      if (replace) router.replace({ query });
      else router.push({ query });
    });
    searchtext.value = "";
  }

  // Bumped by every search; a response whose seq is stale is dropped.
  let searchSeq = 0;

  function searchByImage(file: File): Promise<void> {
    return runImageSearch(() => api.searchByImage(file));
  }

  function searchSimilarRecords(recordId: number): Promise<void> {
    return runImageSearch(() => api.searchSimilarRecords(recordId));
  }

  async function runImageSearch(
    fetch: () => ReturnType<typeof api.searchByImage>,
  ): Promise<void> {
    const seq = ++searchSeq;
    try {
      // Set a placeholder search term to trigger display of image search results
      searchtextpredebounce.value = "🔍";
      searchtext.value = "🔍";
      searching.value = true;
      filterToMissingImage.value = false;
      filterToOnlyImage.value = false;
      apiSearchResults.value = [];
      apiSearchResultsPartial.value = false;
      apiSearchScores.value = {};
      const { results, partial } = await fetch();
      if (seq !== searchSeq) return;
      apiSearchResults.value = results.map((r) => r.record);
      // Store image scores for display on cards
      for (const r of results) {
        apiSearchScores.value[r.record.ID] = { image: r.imageScore };
      }
      apiSearchResultsPartial.value = partial;
      searching.value = false;
    } catch (e) {
      if (seq !== searchSeq) return;
      console.error("Image search failed:", e);
      searching.value = false;
      apiSearchResults.value = [];
      apiSearchResultsPartial.value = false;
    }
  }

  function readname(recordId: number): string {
    if (recordId === 0) return "World";
    return nameMap.value[recordId] ?? String(recordId);
  }

  function hasChildren(recordId: number): boolean {
    return allRecords.value.some((r) => (r.ParentID ?? 0) === recordId);
  }

  // Title, then Ref#, then ID; records missing a field sort after those that have it.
  function compareRecords(a: BackendRecord, b: BackendRecord): number {
    for (const key of ["Title", "ReferenceNumber"] as const) {
      const va = a[key]?.trim() ?? "";
      const vb = b[key]?.trim() ?? "";
      if (!va !== !vb) return va ? -1 : 1;
      const c = va.localeCompare(vb, undefined, {
        numeric: true,
        sensitivity: "base",
      });
      if (c) return c;
    }
    return a.ID - b.ID;
  }

  function listChildLocations(recordId: number): number[] {
    return allRecords.value
      .filter((r) => (r.ParentID ?? 0) === recordId)
      .sort(compareRecords)
      .map((r) => r.ID);
  }

  function load(locationId: number, searchTextVal: string): BackendRecord[] {
    if (searchTextVal.trim()) {
      let results = [...apiSearchResults.value];
      if (filterToMissingImage.value) {
        results = results.filter(
          (e) => !e.Artifacts || e.Artifacts.length === 0,
        );
      } else if (filterToOnlyImage.value) {
        results = results.filter((e) => e.Artifacts && e.Artifacts.length > 0);
      }
      return results;
    }
    return allRecords.value
      .filter((r) => (r.ParentID ?? 0) === locationId)
      .sort(compareRecords);
  }

  function debouncesearch(): void {
    searchtext.value = searchtextpredebounce.value;
  }

  watch(
    [
      searchtext,
      filterworld,
      currentRecord,
      searchImage,
      searchTextEmbedded,
      searchTextSubstring,
    ],
    async ([text]) => {
      // searchByImage sets the placeholder and runs its own query.
      if (text === "🔍") return;
      const seq = ++searchSeq;
      if (!text.trim()) {
        searching.value = false;
        apiSearchResults.value = [];
        apiSearchScores.value = {};
        filterToMissingImage.value = false;
        filterToOnlyImage.value = false;
        clearProgressToast();
        return;
      }

      let query = text;
      filterToMissingImage.value = query.includes("filter:missing-image");
      filterToOnlyImage.value =
        !filterToMissingImage.value && query.includes("filter:only-image");
      query = query
        .replace("filter:missing-image", "")
        .replace("filter:only-image", "")
        .trim();

      clearProgressToast();
      // Clear old results immediately to prevent stale data during load
      apiSearchResults.value = [];
      apiSearchScores.value = {};
      searching.value = true;
      try {
        if (query) {
          const scopeId =
            !filterworld.value && currentRecord.value !== 0
              ? currentRecord.value
              : undefined;
          const { results, partial } = await api.searchRecords(query, {
            parentId: scopeId,
            searchImage: searchImage.value,
            searchTextEmbedded: searchTextEmbedded.value,
            searchTextSubstring: searchTextSubstring.value,
            searchSuggested: searchSuggested.value,
          });
          if (seq !== searchSeq) return;
          if (partial) {
            const scope: PartialScope = {
              scopeId,
              searchImage: searchImage.value,
              searchTextEmbedded: searchTextEmbedded.value,
            };
            progressToastId = useToastsStore().add(
              "Indexing embeddings — results may be incomplete",
              "warn",
              true,
            );

            fetchAndUpdateProgress(scope); // populates searchProgress
          }
          apiSearchResults.value = results.map((r) => r.record);
          const scores: Record<
            number,
            { image?: number; text?: number; suggestion?: number }
          > = {};
          for (const r of results) {
            scores[r.record.ID] = {
              image: r.imageScore,
              text: r.textScore,
              suggestion: (r.record as any).SearchConfidenceSuggestion,
            };
          }
          apiSearchScores.value = scores;
        } else {
          apiSearchResults.value = [];
        }
      } catch (e) {
        if (seq !== searchSeq) return;
        console.error("Search failed:", e);
        apiSearchResults.value = [];
      } finally {
        if (seq === searchSeq) searching.value = false;
      }
    },
  );

  // Clear progress toast on navigation
  watch(currentRecord, () => clearProgressToast());

  // Update progress toast based on searchProgress state
  watch(
    () => searchProgress.value,
    (progress) => {
      if (!progress) {
        if (DEBUG) console.log("[records] progress watch: progress is falsy");
        return;
      }
      const record = progress.record;
      const artifact = progress.artifact;
      // Skip if toast already finalized - prevents redundant watch fires
      if (progressToastId === null) {
        if (DEBUG)
          console.log("[records] progress watch: toast already finalized");
        return;
      }
      if (!record || !artifact) {
        if (DEBUG)
          console.log("[records] progress watch: missing record/artifact");
        return;
      }
      if (DEBUG)
        console.log(
          "[records] embedding progress total:",
          progress.record?.complete?.length ?? 0,
          progress.record?.pending?.length ?? 0,
          progress.artifact?.complete?.length ?? 0,
          progress.artifact?.pending?.length ?? 0,
          "progressToastId:",
          progressToastId,
        );
      const total =
        (record?.complete?.length || 0) +
        (record?.pending?.length || 0) +
        (artifact?.complete?.length || 0) +
        (artifact?.pending?.length || 0);
      const currentCount =
        (record?.pending?.length || 0) + (artifact?.pending?.length || 0);
      if (currentCount === 0) {
        if (progressToastId !== null) {
          if (DEBUG)
            console.log("[records] embedding complete, finalizing toast");
          useToastsStore().update(
            progressToastId,
            "Embeddings ready",
            "success",
          );
          useToastsStore().finalize(progressToastId);
          progressToastId = null;
        }
        return;
      }
      if (progressToastId === null) {
        if (DEBUG)
          console.log("[records] progressToastId null, creating toast");
        progressToastId = useToastsStore().add(
          "Indexing embeddings...",
          "warn",
          true,
        );
      } else {
        if (DEBUG)
          console.log(
            "[records] progressToastId exists:",
            progressToastId,
            "current:",
            currentCount,
            "total:",
            total,
          );
      }
      const newMessage = `Indexed ${total - currentCount}/${total} embeddings`;
      if (DEBUG) console.log("[records] toast update:", newMessage);
      useToastsStore().update(progressToastId, newMessage);
    },
    { deep: true },
  );

  return {
    currentRecord,
    allRecords,
    nameMap,
    recordMap,
    locationtree,
    searchtextpredebounce,
    searchtext,
    moveSearchtext,
    selectedRecordId,
    filterworld,
    searching,
    searchImage,
    searchTextEmbedded,
    searchTextSubstring,
    searchSuggested,
    suggestionProgressTick,
    lastOllamaPullEvent,
    apiSearchResults,
    apiSearchResultsPartial,
    apiSearchScores,
    filterToMissingImage,
    filterToOnlyImage,
    isLoading,
    searchProgress,
    embeddingProgressTick,
    reload,
    connectWS,
    setCurrentRecord,
    searchByImage,
    searchSimilarRecords,
    readname,
    hasChildren,
    listChildLocations,
    load,
    debouncesearch,
  };
});
