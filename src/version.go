package main

import (
	"html"
	"net/http"
	"strings"
)

// Set by Docker and scripts/build.sh at compilation, never at server startup.
var buildVersion = "0"

// Release builds set this to the published version tag.
var releaseVersion = "dev"

func serveVersionedAsset(name, contentType string) http.HandlerFunc {
	data, err := assets.ReadFile("static/" + name)
	if err != nil {
		panic(err)
	}
	body := strings.NewReplacer(
		"__PUSHIE_VERSION__", buildVersion,
		"__PUSHIE_RELEASE__", html.EscapeString(releaseVersion),
	).Replace(string(data))
	return func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", contentType)
		w.Header().Set("Cache-Control", "no-store")
		_, _ = w.Write([]byte(body))
	}
}
