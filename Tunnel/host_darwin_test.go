//go:build darwin && !ios

package main

import (
	"io"
	"net"
	"testing"
	"time"
)

// Exercise the complete relay with loopback fixtures and no Tailscale account.
func TestHostRelay(t *testing.T) {
	listen := func() net.Listener {
		ln, err := net.Listen("tcp4", "127.0.0.1:0")
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { ln.Close() })
		return ln
	}
	source, destination := listen(), listen()
	done := make(chan struct{})
	go func() { serve(source, destination.Addr().String()); close(done) }()
	for i := 0; i < 2; i++ {
		client, err := net.DialTimeout("tcp4", source.Addr().String(), time.Second)
		if err != nil {
			t.Fatal(err)
		}
		deadline := time.Now().Add(3 * time.Second)
		client.SetDeadline(deadline)
		destination.(*net.TCPListener).SetDeadline(deadline)
		host, err := destination.Accept()
		if err != nil {
			t.Fatal(err)
		}
		host.SetDeadline(deadline)
		transfer := func(from, to net.Conn, data string) {
			if _, err := io.WriteString(from, data); err != nil {
				t.Fatal(err)
			}
			buf := make([]byte, len(data))
			if _, err := io.ReadFull(to, buf); err != nil || string(buf) != data {
				t.Fatalf("relay error: %v", err)
			}
		}
		transfer(client, host, "control")
		transfer(host, client, "video")
		client.Close()
		if _, err := host.Read(make([]byte, 1)); err != io.EOF {
			t.Fatalf("expected EOF, got %v", err)
		}
		host.Close()
	}
	source.Close()
	select {
	case <-done:
	case <-time.After(2 * time.Second):
		t.Fatal("listener did not stop")
	}
}
