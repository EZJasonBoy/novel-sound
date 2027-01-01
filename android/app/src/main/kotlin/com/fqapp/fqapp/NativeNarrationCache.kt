package com.fqapp.fqapp

import java.io.File
import java.security.MessageDigest

/** Only controlled native audio entries participate. Other audio trees are read-only. */
internal object NativeNarrationCache {
    private val audioName = Regex("[a-f0-9]{64}")
    private val scopeName = Regex("book-[a-f0-9]{64}")
    private val dartName = Regex("[a-f0-9]{64}(?:\\.retry-[0-9]+-[0-9]+)?\\.(?:mp3|wav|ogg|flac|aac|m4a|webm)")
    private val lock = Any()
    private val leases = mutableMapOf<String, Set<String>>()
    private val retired = mutableSetOf<String>()
    data class Entry(val id: String, val scope: String?, val file: File, val bytes: Long)
    data class Usage(val totalBytes: Long, val bookBytes: Long, val files: Int, val bookFiles: Int, val pinnedBytes: Long) {
        fun toMap() = mapOf("totalBytes" to totalBytes, "bookBytes" to bookBytes, "files" to files,
            "bookFiles" to bookFiles, "pinnedBytes" to pinnedBytes)
    }
    data class Cleared(val removedFiles: Int, val removedBytes: Long, val deferredFiles: Int) {
        fun toMap() = mapOf("removedFiles" to removedFiles, "removedBytes" to removedBytes, "deferredFiles" to deferredFiles)
    }

    fun scope(bookId: String) = "book-" + MessageDigest.getInstance("SHA-256").digest(bookId.toByteArray(Charsets.UTF_8))
        .joinToString("") { "%02x".format(it) }

    private fun files(root: File): List<Entry> {
        val canonical = root.canonicalFile
        fun direct(directory: File, scope: String?): List<Entry> {
            val parent = directory.canonicalFile
            return directory.listFiles().orEmpty().filter {
                it.isFile && it.canonicalFile.parentFile == parent && audioName.matches(it.name)
            }.map { file ->
                val timing = File(directory, "${file.name}.timing")
                val timingBytes = if (timing.isFile && timing.canonicalFile.parentFile == parent) timing.length() else 0L
                Entry(if (scope == null) file.name else "$scope/${file.name}", scope, file, file.length() + timingBytes)
            }
        }
        return direct(root, null) + root.listFiles().orEmpty().filter {
            it.isDirectory && scopeName.matches(it.name) && it.canonicalFile.parentFile == canonical
        }.flatMap { direct(it, it.name) }
    }

    private fun delete(entry: Entry, remove: (File) -> Boolean = { it.delete() }, strict: Boolean = false): Boolean {
        if (!remove(entry.file)) return false
        val timing = File(entry.file.parentFile, "${entry.file.name}.timing")
        if (timing.isFile && timing.canonicalFile.parentFile == entry.file.canonicalFile.parentFile &&
            !remove(timing) && strict && timing.exists()) throw java.io.IOException("无法清理朗读时间标记")
        retired.remove(entry.file.canonicalPath)
        return true
    }

    fun retain(root: File, owner: String, scope: String, keys: Set<String>) = synchronized(lock) {
        val directory = File(root, scope).apply { mkdirs() }
        require(scopeName.matches(scope) && directory.canonicalFile.parentFile == root.canonicalFile)
        for (key in keys.filter { audioName.matches(it) }) {
            val legacy = File(root, key)
            val destination = File(directory, key)
            if (!destination.exists() && legacy.isFile && legacy.canonicalFile.parentFile == root.canonicalFile && legacy.renameTo(destination)) {
                File(root, "$key.timing").renameTo(File(directory, "$key.timing"))
            }
        }
        if (keys.isEmpty()) leases.remove(owner) else leases[owner] = keys.mapTo(mutableSetOf()) { File(root, "$scope/$it").canonicalPath }
        val pinned = leases.values.flatten().toSet()
        files(root).filter { it.file.canonicalPath in retired && it.file.canonicalPath !in pinned }.forEach { delete(it) }
    }

    fun usage(root: File, scope: String? = null): Usage = synchronized(lock) {
        val entries = files(root)
        val book = entries.filter { it.scope == scope && scope != null }
        val pinned = leases.values.flatten().toSet()
        Usage(entries.sumOf { it.bytes }, book.sumOf { it.bytes }, entries.size, book.size,
            entries.filter { it.file.canonicalPath in pinned }.sumOf { it.bytes })
    }

    fun clearBook(root: File, scope: String, remove: (File) -> Boolean = { it.delete() }): Cleared = synchronized(lock) {
        val pinned = leases.values.flatten().toSet()
        var count = 0; var bytes = 0L; var deferred = 0
        for (entry in files(root).filter { it.scope == scope }) {
            retired.add(entry.file.canonicalPath)
            if (entry.file.canonicalPath in pinned) deferred++
            else if (delete(entry, remove, strict = true)) { count++; bytes += entry.bytes }
            else if (entry.file.exists()) throw java.io.IOException("无法清理后台朗读音频")
        }
        Cleared(count, bytes, deferred)
    }

    fun prune(root: File, budget: Long, pins: Set<String> = emptySet()): Set<String> = synchronized(lock) {
        val entries = files(root)
        val pinned = pins + leases.values.flatten()
        val removed = mutableSetOf<String>()
        var total = entries.sumOf { it.bytes }
        for (entry in entries.sortedBy { it.file.lastModified() }) {
            if (entry.id in pins || entry.file.canonicalPath in pinned) continue
            if (total <= budget.coerceAtLeast(0) && entry.file.canonicalPath !in retired) continue
            if (delete(entry)) { removed.add(entry.id); total -= entry.bytes }
        }
        val directories = listOf(root) + root.listFiles().orEmpty().filter {
            it.isDirectory && scopeName.matches(it.name) && it.canonicalFile.parentFile == root.canonicalFile
        }
        for (directory in directories) directory.listFiles().orEmpty().filter {
            it.isFile && it.canonicalFile.parentFile == directory.canonicalFile &&
                it.name.endsWith(".timing") && audioName.matches(it.name.removeSuffix(".timing"))
        }.forEach { if (!File(directory, it.name.removeSuffix(".timing")).isFile) it.delete() }
        removed
    }

    /** Counts the existing Dart cache without deleting or changing any entry. */
    fun dartBytes(root: File): Long {
        val canonical = root.canonicalFile
        fun count(directory: File) = directory.listFiles().orEmpty().filter {
            it.isFile && it.canonicalFile.parentFile == directory.canonicalFile && dartName.matches(it.name)
        }.sumOf { file ->
            val timing = File(directory, "${file.name}.timing")
            file.length() + if (timing.isFile && timing.canonicalFile.parentFile == directory.canonicalFile) timing.length() else 0L
        }
        return count(root) + root.listFiles().orEmpty().filter {
            it.isDirectory && scopeName.matches(it.name) && it.canonicalFile.parentFile == canonical
        }.sumOf(::count)
    }
}
