package main

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"

	"github.com/malwikl/authkit"
)

func newApplication(cfg config, db *store) (*application, error) {
	app := &application{cfg: cfg, db: db, limiter: requestLimiter{limits: make(map[string]limitInfo)}}
	bootstrapCode := cfg.bootstrapOTP
	if bootstrapCode == "" {
		// AuthKit requires a code even when Pushie has disabled setup.
		// The bootstrap route also checks availability before calling AuthKit.
		var err error
		bootstrapCode, err = secret()
		if err != nil {
			return nil, err
		}
	}
	provider, err := authkit.New(authkit.Config{
		Mode: authkit.ModePasskey, DisplayName: "pushie",
		RPID: cfg.rpID, Origins: []string{cfg.origin},
		BootstrapCode: bootstrapCode, CookieName: app.cookieName(), SecureCookies: cfg.secureCookies,
		CeremonyTTL: ceremonyTTL, SessionTTL: loginTTL,
	}, db)
	if err != nil {
		return nil, err
	}
	app.auth = provider
	return app, nil
}

type authFinishInput struct {
	CeremonyID string          `json:"ceremonyId"`
	Response   json.RawMessage `json:"response"`
}

func (a *application) authRoutes(mux *http.ServeMux) {
	provider := a.auth.Handler()
	register := func(path, providerPath string, input func() any, signedIn bool) {
		handle := func(w http.ResponseWriter, r *http.Request) {
			if !a.browserOrigin(w, r) || !a.rateLimit(w, r) {
				return
			}
			request := r.Clone(r.Context())
			request.URL.Path = providerPath
			request.URL.RawPath = ""
			request.RemoteAddr = a.clientIP(r)
			if input != nil {
				value := input()
				if !decode(w, r, value) {
					return
				}
				if providerPath == "/auth/bootstrap/begin" && !a.db.bootstrapAvailable(a.cfg.bootstrapOTP) {
					failure(w, http.StatusForbidden, "Ersteinrichtung nicht verfügbar oder Code ungültig")
					return
				}
				if invite, ok := value.(*inviteRegistrationInput); ok {
					value = map[string]string{"code": invite.Invite}
				}
				body, err := json.Marshal(value)
				if err != nil {
					failure(w, http.StatusBadRequest, "Ungültiges JSON")
					return
				}
				request.Body = io.NopCloser(bytes.NewReader(body))
				request.ContentLength = int64(len(body))
			}
			result := httptest.NewRecorder()
			provider.ServeHTTP(result, request)
			for name, values := range result.Header() {
				for _, value := range values {
					w.Header().Add(name, value)
				}
			}
			if result.Code >= 400 {
				var payload struct{ Error string }
				if json.Unmarshal(result.Body.Bytes(), &payload) == nil {
					if message, ok := authErrorMessages[payload.Error]; ok {
						failure(w, result.Code, message)
						return
					}
				}
			}
			w.WriteHeader(result.Code)
			_, _ = w.Write(result.Body.Bytes())
		}
		if signedIn {
			mux.HandleFunc("POST "+path, a.requireUser(func(w http.ResponseWriter, r *http.Request, _ *user) {
				handle(w, r)
			}))
			return
		}
		mux.HandleFunc("POST "+path, handle)
	}

	finish := func() any { return new(authFinishInput) }
	register("/api/auth/bootstrap/begin", "/auth/bootstrap/begin", func() any {
		return new(struct {
			Name string `json:"name"`
			Code string `json:"code"`
		})
	}, false)
	register("/api/auth/bootstrap/finish", "/auth/bootstrap/finish", finish, false)
	register("/api/auth/register/begin", "/auth/invitations/register/begin", func() any { return new(inviteRegistrationInput) }, false)
	register("/api/auth/register/finish", "/auth/invitations/register/finish", finish, false)
	register("/api/auth/login/begin", "/auth/login/begin", nil, false)
	register("/api/auth/login/finish", "/auth/login/finish", finish, false)
	register("/api/auth/logout", "/auth/logout", nil, true)
	register("/api/me/passkeys/begin", "/auth/passkeys/begin", nil, true)
	register("/api/me/passkeys/finish", "/auth/passkeys/finish", finish, true)
}

type inviteRegistrationInput struct {
	Invite string `json:"invite"`
}

var authErrorMessages = map[string]string{
	"Invalid request body":                                "Ungültiges JSON",
	"Invalid authentication response":                     "Ungültige Anmeldung",
	"Authentication request expired or already used":      "Anfrage abgelaufen oder bereits verwendet",
	"First-user setup code or name is invalid":            "Ersteinrichtung nicht verfügbar oder Code ungültig",
	"First-user setup is no longer available":             "Ersteinrichtung nicht verfügbar oder Code ungültig",
	"First-user setup was already completed":              "Ersteinrichtung bereits abgeschlossen oder Speicherung fehlgeschlagen",
	"Could not create account":                            "Zufallsquelle fehlgeschlagen",
	"Could not start passkey setup":                       "WebAuthn Initialisierung fehlgeschlagen",
	"Could not start passkey sign-in":                     "WebAuthn Initialisierung fehlgeschlagen",
	"Authentication service is busy":                      "Zu viele Anfragen",
	"Too many authentication requests":                    "Zu viele Anfragen",
	"Passkey registration could not be verified":          "Passkey-Verifikation fehlgeschlagen",
	"Passkey sign-in could not be verified":               "Passkey-Verifikation fehlgeschlagen",
	"Could not create session":                            "Sitzung fehlgeschlagen",
	"Could not end session":                               "Sitzung fehlgeschlagen",
	"Invitation is invalid or expired":                    "Einladung ungültig oder abgelaufen",
	"Invitation was already used or expired":              "Einladung bereits verwendet oder Speicherung fehlgeschlagen",
	"Could not update passkey":                            "Passkey konnte nicht gespeichert werden",
	"Passkey is already registered or could not be saved": "Passkey bereits vorhanden oder Speicherung fehlgeschlagen",
	"Sign in to add a passkey":                            "Bitte anmelden",
	"Sign in again to add a passkey":                      "Andere Sitzung",
}
