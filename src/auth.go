package main

import (
	"net"
	"net/http"
	"net/netip"
	"strings"
	"sync"
	"time"

	"github.com/malwikl/authkit"
)

const ceremonyTTL = 5 * time.Minute
const loginTTL = 7 * 24 * time.Hour

type limitInfo struct {
	Count   int
	Expires time.Time
}
type requestLimiter struct {
	mu     sync.Mutex
	limits map[string]limitInfo
}

func sessionHash(raw string) string { return authkit.HashSecret(raw) }

func (a *requestLimiter) allow(ip string, max int) bool {
	a.mu.Lock()
	defer a.mu.Unlock()
	l := a.limits[ip]
	if time.Now().After(l.Expires) {
		l = limitInfo{Expires: time.Now().Add(time.Minute)}
	}
	l.Count++
	if len(a.limits) > 2000 {
		for k, v := range a.limits {
			if time.Now().After(v.Expires) {
				delete(a.limits, k)
			}
		}
	}
	if _, exists := a.limits[ip]; !exists && len(a.limits) >= 10000 {
		return false
	}
	a.limits[ip] = l
	return l.Count <= max
}
func (a *application) trustedProxy(ip netip.Addr) bool {
	for _, prefix := range a.cfg.trustedProxies {
		if prefix.Contains(ip.Unmap()) {
			return true
		}
	}
	return false
}
func (a *application) clientIP(r *http.Request) string {
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		host = r.RemoteAddr
	}
	peer, err := netip.ParseAddr(host)
	if err != nil {
		return host
	}
	if !a.trustedProxy(peer) {
		return peer.Unmap().String()
	}
	// Walk right to left, stopping at the first untrusted hop. A trusted
	// proxy must append or overwrite X-Forwarded-For, never pass it unchanged.
	parts := strings.Split(r.Header.Get("X-Forwarded-For"), ",")
	if len(parts) > 16 {
		return peer.Unmap().String()
	}
	current := peer
	for i := len(parts) - 1; i >= 0 && a.trustedProxy(current); i-- {
		next, err := netip.ParseAddr(strings.TrimSpace(parts[i]))
		if err != nil {
			return peer.Unmap().String()
		}
		current = next.Unmap()
	}
	return current.Unmap().String()
}
func (a *application) rateLimit(w http.ResponseWriter, r *http.Request) bool {
	bucket, max := "write", 90
	if r.Method == http.MethodGet {
		bucket, max = "read", 120
	}
	if strings.HasPrefix(r.URL.Path, "/api/auth/") || strings.HasPrefix(r.URL.Path, "/api/me/passkeys") {
		bucket, max = "auth", 30
	}
	if r.URL.Path == "/api/push/ack" {
		bucket, max = "ack", 600
	}
	ip := a.clientIP(r)
	ipBudget := max
	id := ""
	if bucket == "read" || bucket == "write" {
		if account, err := a.auth.User(r); err == nil && account != nil {
			id = account.ID
		}
	}
	if bucket == "read" && id != "" {
		ipBudget = 1200
	}
	if !a.limiter.allow("global:"+bucket, max*100) || !a.limiter.allow(bucket+":"+ip, ipBudget) {
		w.Header().Set("Retry-After", "60")
		failure(w, 429, "Zu viele Anfragen")
		return false
	}
	if bucket == "write" || bucket == "read" {
		userBudget := max
		if bucket == "read" {
			userBudget = 600
		}
		if id != "" && !a.limiter.allow("user:"+bucket+":"+id, userBudget) {
			w.Header().Set("Retry-After", "60")
			failure(w, 429, "Zu viele Anfragen")
			return false
		}
	}
	return true
}
func (a *application) cookieName() string {
	if a.cfg.secureCookies {
		return "__Host-webpush_session"
	}
	return "webpush_session_dev"
}
func (a *application) sessionToken(r *http.Request) string {
	c, err := r.Cookie(a.cookieName())
	if err != nil {
		return ""
	}
	return c.Value
}
func (a *application) currentUser(r *http.Request) *user {
	account, err := a.auth.User(r)
	if err != nil || account == nil {
		return nil
	}
	return a.db.userByID(account.ID)
}

func (a *application) requireUser(fn func(http.ResponseWriter, *http.Request, *user)) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		u := a.currentUser(r)
		if u == nil {
			http.SetCookie(w, &http.Cookie{Name: a.cookieName(), Path: "/", HttpOnly: true,
				Secure: a.cfg.secureCookies, SameSite: http.SameSiteStrictMode, MaxAge: -1})
			w.Header().Set("Clear-Site-Data", `"cache"`)
			failure(w, 401, "Bitte anmelden")
			return
		}
		markAuthorization(r, u.ID, "session")
		if r.Method == "GET" && !a.rateLimit(w, r) {
			return
		}
		if r.Method != "GET" && !a.browserOrigin(w, r) {
			return
		}
		fn(w, r, u)
	}
}
