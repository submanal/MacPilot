//go:build darwin && !ios

package main

// #include <stdlib.h>
import "C"

import (
	"context"
	"io"
	"net"
	"strconv"
	"sync"
	"time"
)

// Host and phone link separate archives. Neither needs a system VPN.
func hostStatus(dir string) string {
	once.Do(func() {
		srv.Dir = dir
		srv.Hostname = "macpilot-mac"
		srv.Logf = func(string, ...any) {}
		srv.UserLogf = func(string, ...any) {}
	})
	lc, err := srv.LocalClient()
	if err != nil {
		return "start"
	}
	ctx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
	defer cancel()
	st, err := lc.StatusWithoutPeers(ctx)
	if err != nil {
		return "wait"
	}
	switch st.BackendState {
	case "Running":
		for _, ip := range st.TailscaleIPs {
			if ip.Is4() {
				return ip.String()
			}
		}
	case "NeedsMachineAuth":
		return "approval"
	}
	if st.AuthURL != "" {
		return st.AuthURL
	}
	return "wait"
}

//export MacPilotHostStatus
func MacPilotHostStatus(directory *C.char) *C.char {
	return C.CString(hostStatus(C.GoString(directory)))
}

var inbound struct {
	sync.Mutex
	listener net.Listener
}

// MacPilotForward(0) stops accepting new connections. The local endpoint
// is an ephemeral TLS listener bound to loopback by the Swift host.
//
//export MacPilotForward
func MacPilotForward(port C.int) C.int {
	inbound.Lock()
	defer inbound.Unlock()
	if inbound.listener != nil {
		inbound.listener.Close()
		inbound.listener = nil
	}
	if port == 0 {
		return 1
	}
	if port < 0 || port > 65535 {
		return 0
	}
	ln, err := srv.Listen("tcp4", ":45981")
	if err != nil {
		return 0
	}
	inbound.listener = ln
	go serve(ln, net.JoinHostPort("127.0.0.1", strconv.Itoa(int(port))))
	return 1
}

func serve(ln net.Listener, dst string) {
	slots := make(chan struct{}, 4)
	for {
		peer, err := ln.Accept()
		if err != nil {
			return
		}
		select {
		case slots <- struct{}{}:
			go func() {
				defer func() { <-slots }()
				defer peer.Close()
				local, err := net.DialTimeout("tcp4", dst, 2*time.Second)
				if err != nil {
					return
				}
				relay(peer, local)
			}()
		default:
			peer.Close()
		}
	}
}

func relay(peer, local net.Conn) {
	defer local.Close()
	go func() { io.Copy(local, peer); local.Close() }()
	io.Copy(peer, local)
}
