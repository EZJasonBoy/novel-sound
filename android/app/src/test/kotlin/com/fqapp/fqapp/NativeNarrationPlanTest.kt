package com.fqapp.fqapp

import java.nio.file.Files
import java.io.File
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class NativeNarrationPlanTest {
    private fun withPlan(action: (File, File) -> Unit) {
        val root = Files.createTempDirectory("native-plan").toFile()
        try {
            val plan = File(root, "session").apply { mkdirs() }
            File(plan, "manifest.json").writeText("""{"version":1,"owner":"session","count":2}""")
            for (i in 0..1) File(plan, "$i.json").writeText(JSONObject()
                .put("id", "$i").put("title", "$i").put("text", "正文")
                .put("clips", org.json.JSONArray().put(JSONObject()
                    .put("key", "a".repeat(64)).put("start", 0).put("end", 2)
                    .put("recipe", JSONObject().put("kind", "system").put("text", "正文")))).toString())
            action(root, plan)
        } finally { root.deleteRecursively() }
    }
    @Test fun completePlanLoadsChapterWithoutAnyEngine() = withPlan { root, plan ->
        val loaded = NativeNarrationPlan(root, plan.path)
        assertEquals(2, loaded.count)
        assertEquals("正文", loaded.chapter(1).text)
        assertEquals(2, loaded.chapter(1).clips.single().end)
    }
    @Test fun oldPlansKeepTheirWakeLeaseUntilAPlaybackSnapshotOverridesIt() = withPlan { root, plan ->
        val loaded = NativeNarrationPlan(root, plan.path)
        assertTrue(loaded.playbackOptions(null).wakeLock)
        assertFalse(loaded.playbackOptions(JSONObject().put("wakeLock", false)).wakeLock)
        loaded.manifest.put("playbackOptions", JSONObject().put("wakeLock", false))
        assertFalse(loaded.playbackOptions(null).wakeLock)
        assertTrue(loaded.playbackOptions(JSONObject().put("wakeLock", true)).wakeLock)
    }
    @Test fun incompleteChapterSetIsNotAdopted() = withPlan { root, plan ->
        File(plan, "1.json").delete()
        assertThrows(IllegalArgumentException::class.java) { NativeNarrationPlan(root, plan.path) }
    }
    @Test fun chapterCoordinatesAreValidatedBeforeUse() = withPlan { root, plan ->
        val file = File(plan, "0.json")
        val data = JSONObject(file.readText())
        data.getJSONArray("clips").getJSONObject(0).put("end", 99)
        file.writeText(data.toString())
        assertThrows(IllegalArgumentException::class.java) { NativeNarrationPlan(root, plan.path).chapter(0) }
    }
    @Test fun optionalPageAndTitleMetadataLoadsAndLegacyChaptersHaveNoPages() = withPlan { root, plan ->
        assertTrue(NativeNarrationPlan(root, plan.path).chapter(1).pageRanges.isEmpty())
        val file = File(plan, "0.json")
        val data = JSONObject(file.readText()).put("titleEnd", 1)
            .put("pageRanges", org.json.JSONArray().put(JSONObject().put("start", 0).put("end", 1))
                .put(JSONObject().put("start", 1).put("end", 2)))
        file.writeText(data.toString())
        val chapter = NativeNarrationPlan(root, plan.path).chapter(0)
        assertEquals(1, chapter.titleEnd)
        assertEquals(listOf(0 until 1, 1 until 2), chapter.pageRanges)
        data.getJSONArray("pageRanges").getJSONObject(1).put("end", 3)
        file.writeText(data.toString())
        assertThrows(IllegalArgumentException::class.java) { NativeNarrationPlan(root, plan.path).chapter(0) }
    }
    @Test fun pageMetadataCannotSplitAUtf16SurrogatePair() = withPlan { root, plan ->
        val file = File(plan, "0.json")
        val data = JSONObject(file.readText()).put("text", "😀正文")
            .put("pageRanges", org.json.JSONArray().put(JSONObject().put("start", 0).put("end", 1)))
        data.getJSONArray("clips").getJSONObject(0).put("end", 4)
        file.writeText(data.toString())
        assertThrows(IllegalArgumentException::class.java) { NativeNarrationPlan(root, plan.path).chapter(0) }
    }
}
