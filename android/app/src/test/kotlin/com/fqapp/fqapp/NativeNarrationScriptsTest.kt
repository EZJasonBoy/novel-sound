package com.fqapp.fqapp

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class NativeNarrationScriptsTest {
    private val rule = JSONObject().put("id", "demo").put("url", "https://speech.example/")
        .put("script", "function synthesize(){return '/speech'}")
    private val manifest = JSONObject().put("httpRuleId", "demo")
        .put("httpSources", JSONObject().put("demo", rule))
    private fun grant() = JSONObject(rule.toString()).put("_localScriptConsent", true)
    private fun check(source: JSONObject, selected: String? = "demo") = NativeNarrationScriptGrant.check(
        manifest, "demo", JSONArray().put(source).toString(), selected)

    @Test fun unchangedApprovedRuleIsUsableButNeverCopiesConsentIntoThePlan() {
        assertEquals(rule.toString(), check(grant()).toString())
        assertFalse(rule.has("_localScriptConsent"))
    }

    @Test fun revokedOrReplacedSourcesCannotRunEvenWhenIdsMatch() {
        assertThrows(IllegalArgumentException::class.java) { check(rule) }
        assertThrows(IllegalArgumentException::class.java) { check(grant(), null) }
        assertThrows(IllegalArgumentException::class.java) { check(grant().put("script", "changed")) }
        assertThrows(IllegalArgumentException::class.java) { check(grant().put("url", "https://other.example/")) }
        assertThrows(IllegalArgumentException::class.java) { check(grant().put("allowLocalTarget", true)) }
    }
}
