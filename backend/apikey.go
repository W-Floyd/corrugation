package backend

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"net/http"
	"strings"
	"time"

	"github.com/danielgtaylor/huma/v2"
	"gorm.io/gorm"
)

// APIKey lets a non-browser client (a CLI) act as its owner. Only the token's hash is stored.
type APIKey struct {
	ID         uint       `gorm:"primarykey" json:"id"`
	CreatedAt  time.Time  `json:"createdAt"`
	OwnerID    uint       `gorm:"not null;index" json:"-"`
	Name       string     `gorm:"not null" json:"name"`
	Hint       string     `gorm:"not null" json:"hint" doc:"Start of the token, to tell keys apart"`
	TokenHash  string     `gorm:"not null;uniqueIndex" json:"-"`
	ReadOnly   bool       `gorm:"not null;default:false" json:"readOnly"`
	LastUsedAt *time.Time `json:"lastUsedAt"`
}

// apiKeyPrefix tells keys from JWTs and local usernames before any lookup,
// so a bad key is rejected instead of falling back to a local username.
const apiKeyPrefix = "crg_"

// readOnlySafe marks a non-GET operation that changes nothing, so read-only keys may call it.
const readOnlySafe = "readOnlySafe"

// lastUsedAt is updated at most this often, so reads don't each cost a write.
const apiKeyTouchInterval = time.Minute

const apiKeyContextKey contextKey = "apiKey"

var errUnknownAPIKey = errors.New("unknown API key")

func hashAPIKey(token string) string {
	sum := sha256.Sum256([]byte(token))
	return hex.EncodeToString(sum[:])
}

func isAPIKeyToken(token string) bool {
	return strings.HasPrefix(token, apiKeyPrefix)
}

// lookupAPIKey resolves a token to its key and owner's username.
func lookupAPIKey(token string) (key APIKey, username string, err error) {
	if err = db.Where("token_hash = ?", hashAPIKey(token)).First(&key).Error; err != nil {
		if errors.Is(err, gorm.ErrRecordNotFound) {
			err = errUnknownAPIKey
		}
		return
	}
	var u User
	if err = db.Select("username").First(&u, key.OwnerID).Error; err != nil {
		return
	}
	if key.LastUsedAt == nil || time.Since(*key.LastUsedAt) > apiKeyTouchInterval {
		now := time.Now()
		db.Model(&APIKey{}).Where("id = ?", key.ID).Update("last_used_at", now)
	}
	return key, u.Username, nil
}

// apiKeyAllows reports whether a key may call op with method.
func apiKeyAllows(key APIKey, method string, op *huma.Operation) bool {
	if !key.ReadOnly {
		return true
	}
	if op == nil {
		return false
	}
	switch method {
	case http.MethodGet, http.MethodHead, http.MethodOptions:
		return true
	}
	safe, _ := op.Metadata[readOnlySafe].(bool)
	return safe
}

func authedByAPIKey(ctx context.Context) bool {
	_, ok := ctx.Value(apiKeyContextKey).(APIKey)
	return ok
}

// requireSessionUser returns the signed-in user for key management: a key may not mint or revoke keys.
func requireSessionUser(ctx context.Context) (*User, error) {
	if authedByAPIKey(ctx) {
		return nil, huma.Error403Forbidden("API keys cannot manage API keys")
	}
	_, user, _, err := UserFromContext(ctx)
	if err != nil {
		return nil, err
	}
	if user == nil {
		return nil, huma.Error400BadRequest("API keys need sign-in to be enabled")
	}
	return user, nil
}

var ListAPIKeysOperation = huma.Operation{
	Method:      http.MethodGet,
	Path:        "/api/apikeys",
	OperationID: "list-api-keys",
	Summary:     "List your API keys",
}

func ListAPIKeys(ctx context.Context, _ *struct{}) (*struct{ Body []APIKey }, error) {
	user, err := requireSessionUser(ctx)
	if err != nil {
		return nil, err
	}
	keys := []APIKey{}
	if err := db.Where("owner_id = ?", user.ID).Order("id").Find(&keys).Error; err != nil {
		return nil, err
	}
	return &struct{ Body []APIKey }{Body: keys}, nil
}

var CreateAPIKeyOperation = huma.Operation{
	Method:        http.MethodPost,
	Path:          "/api/apikeys",
	OperationID:   "create-api-key",
	Summary:       "Create an API key",
	Description:   "Returns the token once; send it as `Authorization: Bearer <token>`.",
	DefaultStatus: http.StatusCreated,
}

type CreatedAPIKey struct {
	Key   APIKey `json:"key"`
	Token string `json:"token"`
}

func CreateAPIKey(ctx context.Context, input *struct {
	Body struct {
		Name     string `json:"name" required:"true" minLength:"1" maxLength:"100"`
		ReadOnly bool   `json:"readOnly,omitempty" doc:"Allow only requests that change nothing"`
	}
}) (*struct{ Body CreatedAPIKey }, error) {
	user, err := requireSessionUser(ctx)
	if err != nil {
		return nil, err
	}
	secret := make([]byte, 32)
	if _, err := rand.Read(secret); err != nil {
		return nil, err
	}
	token := apiKeyPrefix + base64.RawURLEncoding.EncodeToString(secret)
	key := APIKey{
		OwnerID:   user.ID,
		Name:      strings.TrimSpace(input.Body.Name),
		Hint:      token[:len(apiKeyPrefix)+6],
		TokenHash: hashAPIKey(token),
		ReadOnly:  input.Body.ReadOnly,
	}
	if err := db.Create(&key).Error; err != nil {
		return nil, err
	}
	return &struct{ Body CreatedAPIKey }{Body: CreatedAPIKey{Key: key, Token: token}}, nil
}

var DeleteAPIKeyOperation = huma.Operation{
	Method:        http.MethodDelete,
	Path:          "/api/apikeys/{id}",
	OperationID:   "delete-api-key",
	Summary:       "Revoke an API key",
	DefaultStatus: http.StatusNoContent,
}

func DeleteAPIKey(ctx context.Context, input *struct {
	ID uint `path:"id"`
}) (*struct{}, error) {
	user, err := requireSessionUser(ctx)
	if err != nil {
		return nil, err
	}
	res := db.Where("id = ? AND owner_id = ?", input.ID, user.ID).Delete(&APIKey{})
	if res.Error != nil {
		return nil, res.Error
	}
	if res.RowsAffected == 0 {
		return nil, huma.Error404NotFound("API key not found")
	}
	return &struct{}{}, nil
}
