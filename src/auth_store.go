package main

import (
	"context"
	"errors"
	"log/slog"
	"time"

	"github.com/go-webauthn/webauthn/webauthn"
	"github.com/malwikl/authkit"
)

var _ authkit.Store = (*store)(nil)

type authSession struct {
	userID  string
	expires time.Time
}

func authAccount(account *user) *authkit.User {
	if account == nil {
		return nil
	}
	return &authkit.User{
		ID: account.ID, Name: account.Name, Role: account.Role,
		CreatedAt: account.CreatedAt, Credentials: account.Credentials,
	}
}

func pushieAccount(account *authkit.User, role string) *user {
	return &user{
		ID: account.ID, Name: account.Name, Role: role,
		CreatedAt: account.CreatedAt, Credentials: account.Credentials, Topics: []string{},
	}
}

func (s *store) CountUsers(context.Context) (int, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return len(s.db.Users), nil
}

func (s *store) UserByID(_ context.Context, id string) (*authkit.User, error) {
	return authAccount(s.userByID(id)), nil
}

func (s *store) UserByCredential(_ context.Context, rawID, handle []byte) (*authkit.User, error) {
	account, err := s.findPasskey(rawID, handle)
	return authAccount(account), err
}

func (s *store) CreateFirstUser(_ context.Context, account *authkit.User) error {
	return s.registerBootstrapAdmin(pushieAccount(account, "admin"))
}

func (s *store) CreateInvitedUser(_ context.Context, hash string, account *authkit.User) error {
	return s.update(func(d *database) error {
		invite := d.Invites[hash]
		if invite == nil || !invite.Expires.After(time.Now()) {
			return errors.New("invitation expired or used")
		}
		if d.Users[account.ID] != nil {
			return errors.New("duplicate user")
		}
		d.Users[account.ID] = pushieAccount(account, "")
		delete(d.Invites, hash)
		return nil
	})
}

func (s *store) PutCredential(_ context.Context, userID string, credential webauthn.Credential, replace bool) error {
	return s.update(func(d *database) error {
		account := d.Users[userID]
		if account == nil {
			return errors.New("user deleted")
		}
		if replace {
			for i, existing := range account.Credentials {
				if constantBytesEqual(existing.ID, credential.ID) {
					account.Credentials[i] = credential
					return nil
				}
			}
			return errors.New("credential not found")
		}
		for _, other := range d.Users {
			for _, existing := range other.Credentials {
				if constantBytesEqual(existing.ID, credential.ID) {
					return errors.New("credential already registered")
				}
			}
		}
		account.Credentials = append(account.Credentials, credential)
		return nil
	})
}

func (s *store) InvitationByHash(_ context.Context, hash string) (*authkit.Invitation, error) {
	invite := s.invitationByHash(hash)
	if invite == nil {
		return nil, nil
	}
	return &authkit.Invitation{Hash: hash, Name: invite.Name, ExpiresAt: invite.Expires}, nil
}

func (s *store) CreateInvitation(_ context.Context, invite authkit.Invitation) error {
	return s.update(func(d *database) error {
		now := time.Now()
		for hash, existing := range d.Invites {
			if !existing.Expires.After(now) {
				delete(d.Invites, hash)
			}
		}
		if d.Invites[invite.Hash] != nil {
			return errors.New("duplicate invitation")
		}
		d.Invites[invite.Hash] = &invitation{Name: invite.Name, Expires: invite.ExpiresAt}
		return nil
	})
}

// Only the passkey flow is mounted. Account administration stays on Pushie's
// routes, where account deletion can also remove devices and notifications.
var errUnsupportedAuthOperation = errors.New("operation is not available through Pushie's AuthKit store")

func (s *store) UserByIdentity(context.Context, string, string) (*authkit.User, error) {
	return nil, errUnsupportedAuthOperation
}

func (s *store) ListUsers(context.Context) ([]authkit.User, error) {
	return nil, errUnsupportedAuthOperation
}

func (s *store) SetUserRole(context.Context, string, string) error {
	return errUnsupportedAuthOperation
}

func (s *store) DeleteUser(context.Context, string) error {
	return errUnsupportedAuthOperation
}

func (s *store) CreateSession(_ context.Context, hash, userID string, expires time.Time) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.db.Users[userID] == nil {
		return errors.New("user deleted")
	}
	if s.sessions == nil {
		s.sessions = make(map[string]authSession)
	}
	if len(s.sessions) > 1000 {
		now := time.Now()
		for key, session := range s.sessions {
			if !session.expires.After(now) {
				delete(s.sessions, key)
			}
		}
	}
	s.sessions[hash] = authSession{userID: userID, expires: expires}
	slog.Info("auth.session.created", "user_id", userID)
	return nil
}

func (s *store) UserForSession(_ context.Context, hash string) (*authkit.User, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	session, ok := s.sessions[hash]
	if !ok || !session.expires.After(time.Now()) {
		return nil, nil
	}
	account := s.db.Users[session.userID]
	if account == nil {
		return nil, nil
	}
	// AuthKit uses the credentials when adding a passkey.
	return authAccount(cloneUser(account)), nil
}

func (s *store) DeleteSession(ctx context.Context, hash string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	session := s.sessions[hash]
	delete(s.sessions, hash)
	slog.InfoContext(ctx, "auth.session.revoked", "user_id", session.userID)
	return nil
}

func (s *store) revokeUserSessions(userID string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	for hash, session := range s.sessions {
		if session.userID == userID {
			delete(s.sessions, hash)
		}
	}
}
