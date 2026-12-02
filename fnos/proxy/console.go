package main

import (
	"regexp"
	"strings"
)

// ConsoleStatus 是从 CrossDesk 无头控制台输出里解析出的最新状态。
// 控制台在 LANG=zh_CN.UTF-8 下输出中文标签（localization_data.h 的 console_*）。
type ConsoleStatus struct {
	Known    bool   `json:"known"`    // 至少见过一次“状态:”行
	Online   bool   `json:"online"`   // 状态: 在线
	ID       string `json:"id"`       // 设备 ID，未分配为空
	Password string `json:"password"` // 连接密码（6 位字母数字），未分配为空
}

var (
	reANSI   = regexp.MustCompile(`\x1b\[[0-9;?]*[A-Za-z]`)
	reID     = regexp.MustCompile(`^[0-9A-Za-z_-]{1,32}$`)
	rePwdVal = regexp.MustCompile(`^[A-Za-z0-9]{6}$`)
)

// ParseConsole 按出现顺序扫描所有行，后出现的状态块覆盖前面的。
func ParseConsole(text string) ConsoleStatus {
	var st ConsoleStatus
	for _, line := range strings.Split(reANSI.ReplaceAllString(text, ""), "\n") {
		line = strings.TrimSpace(strings.TrimRight(line, "\r"))
		key, val, ok := strings.Cut(line, ": ")
		if !ok {
			continue
		}
		switch key {
		case "状态":
			st = ConsoleStatus{Known: true, Online: val == "在线"}
		case "设备 ID":
			if reID.MatchString(val) {
				st.ID = val
			}
		case "连接密码":
			if rePwdVal.MatchString(val) {
				st.Password = val
			}
		}
	}
	return st
}
