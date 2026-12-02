package main

import "testing"

func TestParseConsoleTakesLatestBlock(t *testing.T) {
	text := "CrossDesk 无头控制台\r\n\x1b[0m状态: 未连接服务器\r\n设备 ID: 等待分配\r\n连接密码: 等待分配\r\n" +
		"\n状态: 在线\n设备 ID: 319332049\n连接密码: juHD0C\nstatus\n"
	got := ParseConsole(text)
	want := ConsoleStatus{Known: true, Online: true, ID: "319332049", Password: "juHD0C"}
	if got != want {
		t.Fatalf("%+v", got)
	}
}

func TestParseConsoleWaitingAndOffline(t *testing.T) {
	got := ParseConsole("状态: 未连接服务器\n设备 ID: 等待分配\n连接密码: 等待分配\n")
	if !got.Known || got.Online || got.ID != "" || got.Password != "" {
		t.Fatalf("%+v", got)
	}
	if got := ParseConsole("随便什么\n"); got.Known {
		t.Fatalf("%+v", got)
	}
}

func TestParseConsoleRejectsBadValues(t *testing.T) {
	got := ParseConsole("状态: 在线\n设备 ID: 12<script>\n连接密码: 1234567\n")
	if got.ID != "" || got.Password != "" {
		t.Fatalf("不合法的值不应采用：%+v", got)
	}
}
