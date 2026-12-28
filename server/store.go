package main

import (
	"crypto/pbkdf2"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"database/sql"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode"
	"unicode/utf8"

	_ "modernc.org/sqlite"
)

// Store 是账号库，和每个账号各自的一份数据。
//
// 密码只存加盐后反复散列的结果；会话令牌和订阅密钥是随机数，令牌在库里也只存散列，库泄露了也没法拿去登录。
type Store struct {
	db     *sql.DB
	rounds int
	mu     sync.Mutex // 写数据时先读再写，串行执行
}

const schema = `
CREATE TABLE IF NOT EXISTS users (
  id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE COLLATE NOCASE,
  salt TEXT NOT NULL, hash TEXT NOT NULL, rounds INTEGER NOT NULL, feed TEXT NOT NULL UNIQUE, created TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS sessions (
  token TEXT PRIMARY KEY, user INTEGER NOT NULL, device TEXT NOT NULL, created TEXT NOT NULL
) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS user_cells (
  user INTEGER NOT NULL, kind TEXT NOT NULL, id TEXT NOT NULL, field TEXT NOT NULL,
  value TEXT NOT NULL, stamp TEXT NOT NULL, seq INTEGER NOT NULL,
  PRIMARY KEY (user, kind, id, field)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS user_cells_seq ON user_cells (user, seq);`

// OpenStore 打开（没有就新建）数据库。path 为 ":memory:" 时开在内存里，测试用。
func OpenStore(path string) (*Store, error) {
	db, err := sql.Open("sqlite", path+"?_pragma=journal_mode(WAL)&_pragma=busy_timeout(5000)&_pragma=synchronous(NORMAL)")
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(1)
	if _, err := db.Exec(schema); err != nil {
		return nil, err
	}
	return &Store{db: db, rounds: 200_000}, nil
}

// UserError 可以直接给用户看。
type UserError string

func (e UserError) Error() string { return string(e) }

type User struct {
	ID         int64
	Name, Feed string
}

type Session struct {
	Token string `json:"token"`
	Name  string `json:"name"`
	Feed  string `json:"feed"`
}

func randomKey() string {
	b := make([]byte, 24)
	rand.Read(b)
	return base64.URLEncoding.EncodeToString(b)
}

func digest(token string) string {
	sum := sha256.Sum256([]byte(token))
	return hex.EncodeToString(sum[:])
}

func stretch(password string, salt []byte, rounds int) string {
	key, err := pbkdf2.Key(sha256.New, password, salt, rounds, 32)
	if err != nil {
		panic(err) // 只有参数写错才会发生
	}
	return base64.StdEncoding.EncodeToString(key)
}

func utcNow() string { return time.Now().UTC().Format(time.RFC3339) }

func checkPassword(p string) error {
	if utf8.RuneCountInString(p) < 8 {
		return UserError("密码至少 8 位")
	}
	if len(p) > 800 {
		return UserError("密码太长")
	}
	return nil
}

func (s *Store) startSession(u User, device string) (Session, error) {
	token := randomKey()
	_, err := s.db.Exec(`INSERT INTO sessions (token, user, device, created) VALUES (?, ?, ?, ?)`, digest(token), u.ID, device, utcNow())
	return Session{token, u.Name, u.Feed}, err
}

// UserCount 是已有几个账号。
func (s *Store) UserCount() (n int, err error) {
	err = s.db.QueryRow(`SELECT COUNT(*) FROM users`).Scan(&n)
	return
}

// Register 新建账号并直接登录。
func (s *Store) Register(name, password, device string) (Session, error) {
	name = strings.TrimSpace(name)
	bad := func(r rune) bool { return unicode.IsSpace(r) || unicode.IsControl(r) || strings.ContainsRune("/:@", r) }
	if n := utf8.RuneCountInString(name); n < 2 || n > 32 || strings.ContainsFunc(name, bad) {
		return Session{}, UserError("用户名要 2 到 32 个字，不能有空格和 / : @")
	}
	if err := checkPassword(password); err != nil {
		return Session{}, err
	}
	var taken int
	if err := s.db.QueryRow(`SELECT COUNT(*) FROM users WHERE name = ?`, name).Scan(&taken); err != nil {
		return Session{}, err
	}
	if taken > 0 {
		return Session{}, UserError("这个用户名已经有人用了")
	}
	salt := make([]byte, 16)
	rand.Read(salt)
	u := User{Name: name, Feed: randomKey()}
	res, err := s.db.Exec(`INSERT INTO users (name, salt, hash, rounds, feed, created) VALUES (?, ?, ?, ?, ?, ?)`,
		name, base64.StdEncoding.EncodeToString(salt), stretch(password, salt, s.rounds), s.rounds, u.Feed, utcNow())
	if err != nil {
		return Session{}, err
	}
	u.ID, _ = res.LastInsertId()
	return s.startSession(u, device)
}

// Check 验证用户名和密码。不对时返回 false，不区分是哪个不对。
func (s *Store) Check(name, password string) (User, bool, error) {
	var u User
	var salt, hash string
	var rounds int
	err := s.db.QueryRow(`SELECT id, name, feed, salt, hash, rounds FROM users WHERE name = ?`, strings.TrimSpace(name)).Scan(&u.ID, &u.Name, &u.Feed, &salt, &hash, &rounds)
	missing := errors.Is(err, sql.ErrNoRows)
	if err != nil && !missing {
		return u, false, err
	}
	if len(password) > 800 {
		return u, false, nil
	}
	if missing { // 没有这个用户也照样算一遍，免得从响应快慢里试出哪些用户名存在
		rounds = s.rounds
	}
	raw, _ := base64.StdEncoding.DecodeString(salt)
	ok := subtle.ConstantTimeCompare([]byte(stretch(password, raw, rounds)), []byte(hash)) == 1
	return u, ok && !missing, nil
}

// Login 登录一台设备。密码不对返回 nil。
func (s *Store) Login(name, password, device string) (*Session, error) {
	u, ok, err := s.Check(name, password)
	if err != nil || !ok {
		return nil, err
	}
	session, err := s.startSession(u, device)
	return &session, err
}

// UserOf 是令牌对应的账号。
func (s *Store) UserOf(token string) (u User, ok bool) {
	err := s.db.QueryRow(`SELECT u.id, u.name, u.feed FROM sessions s JOIN users u ON u.id = s.user WHERE s.token = ?`, digest(token)).Scan(&u.ID, &u.Name, &u.Feed)
	return u, err == nil
}

// UserOfFeed 是订阅密钥对应的账号。订阅地址里放的是这个只能读日程的密钥，不是登录令牌。
func (s *Store) UserOfFeed(feed string) (u User, ok bool) {
	err := s.db.QueryRow(`SELECT id, name, feed FROM users WHERE feed = ?`, feed).Scan(&u.ID, &u.Name, &u.Feed)
	return u, err == nil && feed != ""
}

// unchanged 看这个账号还在不在、密码换过没有（换密码时订阅密钥一起换）。
// 别的进程（命令行）改的也要立刻生效，所以每次都问库。
func (s *Store) unchanged(u User) bool {
	now, ok := s.UserOfFeed(u.Feed)
	return ok && now.ID == u.ID
}

// Logout 退出这一台设备。
func (s *Store) Logout(token string) error {
	_, err := s.db.Exec(`DELETE FROM sessions WHERE token = ?`, digest(token))
	return err
}

// SetPassword 换密码：所有设备退出，订阅地址也换掉。
func (s *Store) SetPassword(id int64, password string) error {
	if err := checkPassword(password); err != nil {
		return err
	}
	salt := make([]byte, 16)
	rand.Read(salt)
	if _, err := s.db.Exec(`UPDATE users SET salt = ?, hash = ?, rounds = ?, feed = ? WHERE id = ?`,
		base64.StdEncoding.EncodeToString(salt), stretch(password, salt, s.rounds), s.rounds, randomKey(), id); err != nil {
		return err
	}
	_, err := s.db.Exec(`DELETE FROM sessions WHERE user = ?`, id)
	return err
}

// DeleteUser 删掉账号和它的全部数据。
func (s *Store) DeleteUser(id int64) error {
	for _, q := range []string{`DELETE FROM sessions WHERE user = ?`, `DELETE FROM user_cells WHERE user = ?`, `DELETE FROM users WHERE id = ?`} {
		if _, err := s.db.Exec(q, id); err != nil {
			return err
		}
	}
	return nil
}

// Cell 是一个格子：某条记录的某个字段在某一刻的值。合并时逐格比戳，后写的赢。
type Cell struct {
	Kind  string          `json:"k"`
	ID    string          `json:"i"`
	Field string          `json:"f"`
	Value json.RawMessage `json:"v"`
	Stamp string          `json:"s"`
}

func (c Cell) valid() bool {
	if c.Kind == "" || c.ID == "" || c.Field == "" || c.Stamp == "" {
		return false
	}
	return len(c.Value) == 0 || c.Value[0] != '{' && c.Value[0] != '['
}

// Exchange 合并 cells，然后返回序号大于 since 的全部格子和当前最大序号。每个被采纳的格子得到一个递增的序号。
func (s *Store) Exchange(user int64, since int64, cells []Cell) ([]Cell, int64, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	tx, err := s.db.Begin()
	if err != nil {
		return nil, 0, err
	}
	defer tx.Rollback()
	var seq int64
	if err := tx.QueryRow(`SELECT COALESCE(MAX(seq), 0) FROM user_cells WHERE user = ?`, user).Scan(&seq); err != nil {
		return nil, 0, err
	}
	for _, c := range cells {
		if len(c.Value) == 0 {
			c.Value = json.RawMessage("null")
		}
		res, err := tx.Exec(`INSERT INTO user_cells (user, kind, id, field, value, stamp, seq) VALUES (?, ?, ?, ?, ?, ?, ?)
			ON CONFLICT DO UPDATE SET value = excluded.value, stamp = excluded.stamp, seq = excluded.seq WHERE excluded.stamp > stamp`,
			user, c.Kind, c.ID, c.Field, string(c.Value), c.Stamp, seq+1)
		if err != nil {
			return nil, 0, err
		}
		if n, _ := res.RowsAffected(); n > 0 {
			seq++
		}
	}
	out := []Cell{}
	if since < seq {
		rows, err := tx.Query(`SELECT kind, id, field, value, stamp FROM user_cells WHERE user = ? AND seq > ? ORDER BY seq`, user, since)
		if err != nil {
			return nil, 0, err
		}
		defer rows.Close()
		for rows.Next() {
			var c Cell
			var v string
			if err := rows.Scan(&c.Kind, &c.ID, &c.Field, &v, &c.Stamp); err != nil {
				return nil, 0, err
			}
			c.Value = json.RawMessage(v)
			out = append(out, c)
		}
		if err := rows.Err(); err != nil {
			return nil, 0, err
		}
	}
	return out, seq, tx.Commit()
}

// Record 是一条记录现在的样子。
type Record struct {
	ID     string
	Fields map[string]any
	Seq    int64 // 最近一次改动的序号
	stamps map[string]string
}

func (r *Record) str(f string) string { v, _ := r.Fields[f].(string); return v }
func (r *Record) deleted() bool       { return r.Fields["deleted"] == true }
func (r *Record) num(f string) int    { v, _ := r.Fields[f].(float64); return int(v) }

// Records 取某一种记录的全部（包括删掉的），和这个账号当前的最大序号。
func (s *Store) Records(user int64, kind string) (map[string]*Record, int64, error) {
	rows, err := s.db.Query(`SELECT id, field, value, stamp, seq FROM user_cells WHERE user = ? AND kind = ?`, user, kind)
	if err != nil {
		return nil, 0, err
	}
	out := map[string]*Record{}
	for rows.Next() {
		var id, field, value, stamp string
		var seq int64
		if err := rows.Scan(&id, &field, &value, &stamp, &seq); err != nil {
			rows.Close()
			return nil, 0, err
		}
		r := out[id]
		if r == nil {
			r = &Record{ID: id, Fields: map[string]any{}, stamps: map[string]string{}}
			out[id] = r
		}
		var v any
		json.Unmarshal([]byte(value), &v)
		r.Fields[field], r.stamps[field], r.Seq = v, stamp, max(r.Seq, seq)
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		return nil, 0, err
	}
	var seq int64
	err = s.db.QueryRow(`SELECT COALESCE(MAX(seq), 0) FROM user_cells WHERE user = ?`, user).Scan(&seq)
	return out, seq, err
}

// Update 由服务端来改一条记录（日历软件写进来的）。只写有变化的字段，戳保证比原来的新。
func (s *Store) Update(user int64, kind string, r *Record, fields map[string]any) error {
	var cells []Cell
	ms := time.Now().UnixMilli()
	for f, v := range fields {
		old, had := r.Fields[f]
		if had && old == v || !had && v == nil {
			continue
		}
		at := ms
		if was, err := strconv.ParseInt(strings.SplitN(r.stamps[f], ":", 2)[0], 10, 64); err == nil && was >= at {
			at = was + 1
		}
		raw, err := json.Marshal(v)
		if err != nil {
			return err
		}
		cells = append(cells, Cell{kind, r.ID, f, raw, fmt.Sprintf("%013d:%04x:server", at, len(cells))})
	}
	if len(cells) == 0 {
		return nil
	}
	_, _, err := s.Exchange(user, 1<<62, cells)
	return err
}
