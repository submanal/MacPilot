package main

// #include <stdlib.h>
import "C"

import (
	"context"
	"io"
	"net"
	"net/netip"
	"strconv"
	"sync"
	"tailscale.com/tsnet"
	"time"
)

var srv tsnet.Server
var once sync.Once

// MacPilotRoute returns a login URL, a status, or a single-use loopback port.
// Only the encrypted MacPilot stream goes through this process-local node.
//
//export MacPilotRoute
func MacPilotRoute(directory, host *C.char) *C.char {
	return C.CString(route(C.GoString(directory), C.GoString(host)))
}

func route(dir, host string) string {
	ip, err := netip.ParseAddr(host)
	if err != nil || !netip.MustParsePrefix("100.64.0.0/10").Contains(ip) {
		return "invalid"
	}
	once.Do(func() {
		srv.Dir = dir
		srv.Hostname = "macpilot-iphone"
		srv.UserLogf = func(string, ...any) {}
		srv.Logf = func(string, ...any) {}
	})
	lc, err := srv.LocalClient()
	if err != nil {
		return "start"
	}
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	status, err := lc.StatusWithoutPeers(ctx)
	if err != nil {
		return "status"
	}
	if status.BackendState != "Running" {
		if status.AuthURL != "" {
			return status.AuthURL
		}
		if status.BackendState == "NeedsMachineAuth" {
			return "approval"
		}
		return "wait"
	}
	remote, err := srv.Dial(ctx, "tcp", net.JoinHostPort(host, "45981"))
	if err != nil {
		return "offline"
	}
	listener, err := net.ListenTCP("tcp4", &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		remote.Close()
		return "listen"
	}
	port := listener.Addr().(*net.TCPAddr).Port
	go func() {
		defer remote.Close()
		listener.SetDeadline(time.Now().Add(5 * time.Second))
		client, err := listener.AcceptTCP()
		listener.Close()
		if err != nil {
			return
		}
		defer client.Close()
		go func() { io.Copy(remote, client); remote.Close() }()
		io.Copy(client, remote)
	}()
	return strconv.Itoa(port)
}
func main() {}
