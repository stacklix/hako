// A loopback-only SSH endpoint used by the Windows Agent integration checks.
// Build from apps/server so it uses the repository's pinned crypto dependency.
package main

import (
	"bufio"
	"bytes"
	"crypto/ed25519"
	"crypto/rand"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"sync/atomic"

	"golang.org/x/crypto/ssh"
)

func main() {
	if len(os.Args) != 2 {
		panic("fixture requires a task-owned output directory")
	}
	_, hostKey, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		panic(err)
	}
	hostSigner, err := ssh.NewSignerFromKey(hostKey)
	if err != nil {
		panic(err)
	}
	clientPublic, clientPrivate, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		panic(err)
	}
	private, err := ssh.MarshalPrivateKey(clientPrivate, "fixture")
	if err != nil {
		panic(err)
	}
	keyPath := filepath.Join(os.Args[1], "fixture-client-key-"+fmt.Sprint(os.Getpid()))
	if err := os.WriteFile(keyPath, pem.EncodeToMemory(private), 0600); err != nil {
		panic(err)
	}
	defer os.Remove(keyPath)
	public, err := ssh.NewPublicKey(clientPublic)
	if err != nil {
		panic(err)
	}
	var passwordCalls, keyCalls atomic.Int32
	config := &ssh.ServerConfig{
		PasswordCallback: func(meta ssh.ConnMetadata, password []byte) (*ssh.Permissions, error) {
			passwordCalls.Add(1)
			if meta.User() != "fixture-user" || string(password) != "fixture-password" {
				return nil, errors.New("fixture authentication failed")
			}
			return nil, nil
		},
		PublicKeyCallback: func(meta ssh.ConnMetadata, key ssh.PublicKey) (*ssh.Permissions, error) {
			keyCalls.Add(1)
			if meta.User() != "fixture-user" || !bytes.Equal(key.Marshal(), public.Marshal()) {
				return nil, errors.New("fixture key rejected")
			}
			return nil, nil
		},
	}
	config.AddHostKey(hostSigner)
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		panic(err)
	}
	defer listener.Close()
	encoder := json.NewEncoder(os.Stdout)
	_ = encoder.Encode(map[string]any{"port": listener.Addr().(*net.TCPAddr).Port, "fingerprint": ssh.FingerprintSHA256(hostSigner.PublicKey()), "keyPath": keyPath})
	go func() {
		for {
			connection, err := listener.Accept()
			if err != nil {
				return
			}
			go func() {
				defer connection.Close()
				server, channels, requests, err := ssh.NewServerConn(connection, config)
				if err != nil {
					return
				}
				defer server.Close()
				go ssh.DiscardRequests(requests)
				for request := range channels {
					if request.ChannelType() != "session" {
						_ = request.Reject(ssh.UnknownChannelType, "session required")
						continue
					}
					channel, messages, err := request.Accept()
					if err != nil {
						return
					}
					go func() {
						defer channel.Close()
						go func() {
							for message := range messages {
								switch message.Type {
								case "pty-req", "window-change":
									_ = message.Reply(true, nil)
								case "shell":
									_ = message.Reply(true, nil)
									_, _ = channel.Write([]byte("fixture$ "))
								default:
									_ = message.Reply(false, nil)
								}
							}
						}()
						_, _ = io.Copy(channel, channel)
					}()
				}
			}()
		}
	}()
	scanner := bufio.NewScanner(os.Stdin)
	for scanner.Scan() {
		if scanner.Text() == "exit" {
			return
		}
		if scanner.Text() == "stats" {
			_ = encoder.Encode(map[string]int32{"passwordCalls": passwordCalls.Load(), "keyCalls": keyCalls.Load()})
		}
	}
}
