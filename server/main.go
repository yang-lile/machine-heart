// 机心的服务端：给网页端跑模型，管账号，给每个账号的设备做同步，给日历软件提供 CalDAV 和订阅地址。
package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"runtime/debug"
	"strings"
	"time"
	_ "time/tzdata" // 空镜像里没有时区库

	"machineheart/intake"
)

var version = "dev" // 构建时 -ldflags "-X main.version=..."

func env(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}

const usage = `用法：
  heart                     启动服务
  heart users               列出账号
  heart passwd <用户名>     重设密码（从标准输入读一行），会退出它的所有设备
  heart delete-user <用户名> 删掉账号和它的全部数据
  heart backup <目标文件>   生成一致的数据库快照，服务运行中也能做
  heart healthcheck | version

环境变量：
  HEART_ADDR    监听地址，默认 :8080
  HEART_DB      数据库文件，默认 data/heart.db
  HEART_MODEL   模型目录，默认 ../app/assets/model
  HEART_WEB     网页目录，默认 ../app/build/web
  HEART_FONTS   缺字兜底的字体目录（tools/fetch_fallback_fonts.py 下载），没有就用 Google Fonts
  HEART_INVITE  邀请码。不设时只有第一个账号能注册
  TZ            日历里的时间按哪个时区换算
`

func main() {
	log.SetFlags(log.LstdFlags | log.Lmsgprefix)
	if len(os.Args) > 1 {
		if err := command(os.Args[1:]); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
		return
	}
	if err := serve(); err != nil {
		log.Fatal(err)
	}
}

func openDB() (*Store, error) {
	path := env("HEART_DB", "data/heart.db")
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return nil, err
	}
	return OpenStore(path)
}

func serve() error {
	start := time.Now()
	dir := env("HEART_MODEL", "../app/assets/model")
	model := readModelInfo(dir)
	analyzer, err := intake.NewAnalyzer(filepath.Join(dir, model.File), filepath.Join(dir, "vocab.json"))
	if err != nil {
		return err
	}
	debug.FreeOSMemory() // 读模型文件时占的那份还给系统
	store, err := openDB()
	if err != nil {
		return err
	}
	s := NewServer(store, analyzer)
	s.invite, s.model = os.Getenv("HEART_INVITE"), model.Version
	if web := env("HEART_WEB", "../app/build/web"); isDir(web) {
		fonts := env("HEART_FONTS", "../app/build/fallback-fonts")
		if !isDir(fonts) {
			fonts = ""
		}
		s.static = newStatic(web, fonts)
	} else {
		log.Printf("提示：%s 不存在，只提供接口，不提供网页", web)
	}
	n, err := store.UserCount()
	if err != nil {
		return err
	}
	addr := env("HEART_ADDR", ":8080")
	log.Printf("机心 %s，模型 %s，%d 个账号，注册：%s，启动用时 %d 毫秒，监听 %s", version, model.Version, n, s.signup(), time.Since(start).Milliseconds(), addr)
	srv := &http.Server{Addr: addr, Handler: s, ReadHeaderTimeout: 10 * time.Second, ReadTimeout: 2 * time.Minute, IdleTimeout: 2 * time.Minute}
	return srv.ListenAndServe()
}

func isDir(p string) bool { st, err := os.Stat(p); return err == nil && st.IsDir() }

type modelInfo struct {
	Version string `json:"version"`
	File    string `json:"file"`
}

func readModelInfo(dir string) modelInfo {
	m := modelInfo{Version: "未知", File: "intake.onnx"}
	if raw, err := os.ReadFile(filepath.Join(dir, "model.json")); err == nil {
		json.Unmarshal(raw, &m)
	}
	return m
}

func command(args []string) error {
	switch args[0] {
	case "version":
		fmt.Println(version)
		return nil
	case "healthcheck": // 镜像里没有 shell，compose 的健康检查用它
		addr := env("HEART_ADDR", ":8080")
		c := http.Client{Timeout: 3 * time.Second}
		resp, err := c.Get("http://127.0.0.1" + addr[strings.LastIndex(addr, ":"):] + "/api/health")
		if err != nil {
			return err
		}
		if resp.StatusCode != 200 {
			return fmt.Errorf("状态 %d", resp.StatusCode)
		}
		return nil
	case "users", "passwd", "delete-user", "backup":
	default:
		return fmt.Errorf("%s", usage)
	}
	store, err := openDB()
	if err != nil {
		return err
	}
	defer store.db.Close()
	if args[0] == "users" {
		rows, err := store.db.Query(`SELECT name, created, (SELECT COUNT(*) FROM sessions WHERE user = users.id), (SELECT COUNT(DISTINCT id) FROM user_cells WHERE user = users.id AND kind = 'task') FROM users ORDER BY id`)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var name, created string
			var sessions, tasks int
			if err := rows.Scan(&name, &created, &sessions, &tasks); err != nil {
				return err
			}
			fmt.Printf("%s\t注册于 %s\t%d 台设备\t%d 条任务\n", name, created, sessions, tasks)
		}
		return rows.Err()
	}
	if len(args) != 2 {
		return fmt.Errorf("%s", usage)
	}
	if args[0] == "backup" {
		if _, err := store.db.Exec(`VACUUM INTO ?`, args[1]); err != nil {
			return err
		}
		n, err := store.UserCount()
		fmt.Printf("备份完成：%s（%d 个账号）\n", args[1], n)
		return err
	}
	var id int64
	if err := store.db.QueryRow(`SELECT id FROM users WHERE name = ?`, args[1]).Scan(&id); err != nil {
		return fmt.Errorf("没有账号 %q", args[1])
	}
	if args[0] == "delete-user" {
		if err := store.DeleteUser(id); err != nil {
			return err
		}
		fmt.Println("已删除", args[1])
		return nil
	}
	fmt.Fprint(os.Stderr, "新密码：")
	line, _ := bufio.NewReader(os.Stdin).ReadString('\n')
	if err := store.SetPassword(id, strings.TrimRight(line, "\r\n")); err != nil {
		return err
	}
	fmt.Println("改好了，所有设备都要重新登录")
	return nil
}
