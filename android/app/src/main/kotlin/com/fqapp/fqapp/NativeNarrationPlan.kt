package com.fqapp.fqapp

import java.io.File
import org.json.JSONObject

/** A committed directory is immutable. A missing chapter prevents handoff. */
internal class NativeNarrationPlan(root: File, path: String) {
    val directory = File(path).canonicalFile
    val manifest: JSONObject
    val count: Int
    init {
        require(directory.parentFile == root.canonicalFile && directory.isDirectory)
        val file = File(directory, "manifest.json")
        require(file.length() in 1..(2L * 1024 * 1024))
        manifest = JSONObject(file.readText())
        require(manifest.getInt("version") == 1)
        count = manifest.getInt("count")
        require(count in 1..100_000)
        require(manifest.getString("owner").matches(Regex("[a-zA-Z0-9_-]{1,100}")))
        for (index in 0 until count) {
            val chapter = File(directory, "$index.json")
            require(chapter.canonicalFile.parentFile == directory && chapter.length() in 1..(8L * 1024 * 1024))
        }
    }
    fun playbackOptions(override: JSONObject?): NativeNarrationOptions {
        val values = override ?: manifest.optJSONObject("playbackOptions")
        // Before plans carried settings, the service held a lease throughout playback.
        // Once a snapshot exists, respect its wake switch (including explicit off).
        return if (values == null) NativeNarrationOptions(wakeLock = true)
        else NativeNarrationOptions.fromJson(values)
    }

    fun chapter(index: Int): NativeNarrationQueue.Chapter {
        require(index in 0 until count)
        val data = JSONObject(File(directory, "$index.json").readText())
        val text = data.getString("text")
        val clips = data.getJSONArray("clips")
        val titleEnd = data.optInt("titleEnd")
        require(titleEnd in 0..text.length)
        val pages = NativeNarrationOptions.parsePages(data.optJSONArray("pageRanges"), text.length)
        val pagesWithTitle = if (data.has("pageRangesWithTitle"))
            NativeNarrationOptions.parsePages(data.optJSONArray("pageRangesWithTitle"), text.length) else pages
        val pagesWithoutTitle = if (data.has("pageRangesWithoutTitle"))
            NativeNarrationOptions.parsePages(data.optJSONArray("pageRangesWithoutTitle"), text.length) else pages
        fun boundary(offset: Int): Boolean = offset == 0 || offset == text.length || !Character.isLowSurrogate(text[offset])
        require(boundary(titleEnd) && (pages + pagesWithTitle + pagesWithoutTitle).all {
            boundary(it.first) && boundary(it.last + 1)
        })
        var previous = 0
        return NativeNarrationQueue.Chapter(data.getString("id"), data.getString("title"), text,
            (0 until clips.length()).map { i ->
                val clip = clips.getJSONObject(i)
                val start = clip.getInt("start"); val end = clip.getInt("end")
                require(start >= previous && end > start && end <= text.length)
                previous = end
                val key = clip.getString("key")
                require(key.matches(Regex("[a-f0-9]{64}")))
                val recipe = clip.getJSONObject("recipe")
                require(recipe.getString("kind") in setOf("system", "http"))
                NativeNarrationQueue.Clip(key, start, end, recipe.toString())
            }, titleEnd, pages, pagesWithTitle, pagesWithoutTitle)
    }
}
