package main

import (
	"archive/tar"
	"archive/zip"
	"bytes"
	"compress/gzip"
	"context"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/thtpark/fdn/internal/api"
	"github.com/thtpark/fdn/internal/domain"
	"github.com/thtpark/fdn/internal/message"
	"github.com/thtpark/fdn/internal/upgrade"
)

func refuse(t *testing.T, action func()) {
	t.Helper()
	defer func() {
		if _, ok := recover().(checkFailure); !ok {
			t.Fatal("expected controlled refusal")
		}
	}()
	action()
}
func sample() options {
	return options{mode: "apply", config: "/test/config/agent.json", instance: "instance_test", founder: "agent_test", generation: 3, fromVersion: "1.4.8", fromCommit: strings.Repeat("a", 40), version: "1.4.9", commit: strings.Repeat("b", 40)}
}
func TestValidateUpdate(t *testing.T) {
	ok := sample()
	ok.validate()
	for _, change := range []func(*options){
		func(o *options) { o.mode = "retry" },
		func(o *options) { o.version = "1.4.8" },
		func(o *options) { o.version = "1.4.7" },
		func(o *options) { o.version = "1.4.8/../../" },
		func(o *options) { o.fromVersion = "1.4.8-release" },
		func(o *options) { o.commit = o.fromCommit },
		func(o *options) { o.fromCommit = "short" },
		func(o *options) { o.generation = 0 },
		func(o *options) { o.founder = "" }, func(o *options) { o.instance = o.founder },
	} {
		x := ok
		change(&x)
		refuse(t, x.validate)
	}
	ok.fromVersion = ok.version
	ok.fromCommit = ok.commit
	refuse(t, ok.validate)
	ok.mode = "status"
	ok.validate()
}
func TestPrecheckAndApplyUseDifferentServerGates(t *testing.T) {
	o := sample()
	prior := domain.UpgradeContext{InstanceID: o.instance, Version: o.fromVersion, Commit: o.fromCommit}
	active := domain.UpgradeContext{InstanceID: o.instance, Version: o.version, Commit: o.commit}
	for _, mode := range []string{"precheck", "apply", "status"} {
		o.mode = mode
		if !o.acceptsServer(active) || o.acceptsServer(prior) != (mode == "precheck") {
			t.Fatal(mode)
		}
		different := active
		different.Commit = o.fromCommit
		if o.acceptsServer(different) {
			t.Fatal("wrong source")
		}
		different = active
		different.InstanceID = "other"
		if o.acceptsServer(different) {
			t.Fatal("wrong instance")
		}
	}
}
func TestServerOnlyContextBindsOnlyTheManualFounder(t *testing.T) {
	o := sample()
	v := domain.UpgradeContext{InstanceID: o.instance, Version: o.version, Commit: o.commit}
	if !o.acceptsServer(v) {
		t.Fatal("older approvals lost their original context")
	}
	o.serverOnly = true
	if o.acceptsServer(v) {
		t.Fatal("server-only verification must identify the Founder")
	}
	me := domain.Agent{ID: o.founder, Founder: true, Active: true, Mode: "manual"}
	v.Agents = []domain.Agent{me}
	if !o.acceptsServer(v) {
		t.Fatal("wrong compact context")
	}
	v.Agents[0].Mode = "ai"
	if o.acceptsServer(v) {
		t.Fatal("accepted changed Founder authority")
	}
	v.Agents = []domain.Agent{me, {ID: "agent_other"}}
	if o.acceptsServer(v) {
		t.Fatal("accepted a roster instead of the authenticated Founder")
	}
}

func TestHistoryCannotBecomeAnInstallation(t *testing.T) {
	for _, mode := range []string{"precheck", "status"} {
		m := profile{options: sample()}
		m.mode = mode
		for _, action := range []string{"challenge", "prepare", "apply"} {
			refuse(t, func() { m.native(action, "example", nil) })
		}
	}
}
func TestNativeSourceBinding(t *testing.T) {
	m := profile{options: sample(), p: upgrade.Policy{Role: "agent", Name: "founder"}}
	c := domain.UpgradeChallenge{Role: "agent", InstanceID: m.instance, TargetID: m.founder, Generation: m.generation, CurrentVersion: m.fromVersion, CurrentCommit: m.fromCommit, PolicySHA256: m.policyHash()}
	check := func(c domain.UpgradeChallenge) { m.challenge(c, m.fromVersion, m.fromCommit) }
	check(c)
	for _, change := range []func(*domain.UpgradeChallenge){
		func(c *domain.UpgradeChallenge) { c.TargetID = "other" },
		func(c *domain.UpgradeChallenge) { c.InstanceID = "other" },
		func(c *domain.UpgradeChallenge) { c.Role = "foundation" },
		func(c *domain.UpgradeChallenge) { c.Generation++ },
		func(c *domain.UpgradeChallenge) { c.CurrentVersion = m.version },
		func(c *domain.UpgradeChallenge) { c.CurrentCommit = m.commit },
		func(c *domain.UpgradeChallenge) { c.PolicySHA256 = domain.Hash("other") },
	} {
		v := c
		change(&v)
		refuse(t, func() { check(v) })
	}
}
func TestOnlyMatchingSafeNativeResult(t *testing.T) {
	o := sample()
	a := domain.UpgradePermit{Proposal: domain.UpgradeProposal{Challenge: domain.UpgradeChallenge{CurrentVersion: o.fromVersion, CurrentCommit: o.fromCommit}, Release: domain.UpgradeRelease{Version: o.version, Commit: o.commit}}}
	prep := domain.UpgradeNativeReply{State: "prepared", Version: o.fromVersion, Commit: o.fromCommit, BackupSHA256: domain.Hash("encrypted")}
	active := domain.UpgradeNativeReply{State: "verified", Version: o.version, Commit: o.commit, BackupSHA256: prep.BackupSHA256, ResumeSafe: true}
	checkResult(a, prep, "prepared")
	checkResult(a, active, "verified")
	refuse(t, func() { checkResult(a, prep, "verified") })
	refuse(t, func() { checkResult(a, active, "prepared") })
	for _, change := range []func(*domain.UpgradeNativeReply){
		func(r *domain.UpgradeNativeReply) { r.Version = o.fromVersion }, func(r *domain.UpgradeNativeReply) { r.Commit = o.fromCommit },
		func(r *domain.UpgradeNativeReply) { r.ResumeSafe = false }, func(r *domain.UpgradeNativeReply) { r.State = "installing" },
		func(r *domain.UpgradeNativeReply) { r.BackupSHA256 = "" }, func(r *domain.UpgradeNativeReply) { r.Error = &domain.Fault{} },
	} {
		v := active
		change(&v)
		refuse(t, func() { checkResult(a, v, "verified") })
	}
}
func TestExistingReceiptIsNeverOverwritten(t *testing.T) {
	d := t.TempDir()
	if err := os.Chmod(d, 0700); err != nil {
		t.Fatal(err)
	}
	p := filepath.Join(d, "event")
	mark(p, "first")
	initial := digest(p, true)
	refuse(t, func() { mark(p, "replacement") })
	if digest(p, true) != initial {
		t.Fatal("receipt overwritten")
	}
	if err := os.Symlink(p, p+".link"); err != nil {
		t.Fatal(err)
	}
	refuse(t, func() { digest(p+".link", true) })
	if err := os.Link(p, p+".alias"); err != nil {
		t.Fatal(err)
	}
	refuse(t, func() { digest(p, true) })
}
func TestUnfinishedAndUncertainArchivesStayProtected(t *testing.T) {
	m := profile{options: sample(), state: t.TempDir()}
	v := job{State: "installing"}
	v.Permit.Proposal.Challenge.ID = "prior"
	v.Permit.Proposal.Release.Version = m.fromVersion
	if m.superseded("prior", v, nil) {
		t.Fatal("prior receipt was treated as historical")
	}
	v.Permit.Proposal.Release.Version = "1.3.8"
	v.Permit.ExpiresAt = time.Now().Add(time.Minute).Unix()
	if m.superseded("prior", v, nil) {
		t.Fatal("live permit")
	}
	v.Permit.ExpiresAt = 1
	if err := os.Mkdir(filepath.Join(m.state, "prior"), 0700); err != nil {
		t.Fatal(err)
	}
	mark(filepath.Join(m.state, "prior", "before-upgrade.tar.age"), "partial")
	if m.superseded("prior", v, nil) {
		t.Fatal("retained partial archive")
	}
}
func TestCompareSignedZipToInstalledBinaries(t *testing.T) {
	makeZip := func(names []string) []byte {
		var out bytes.Buffer
		z := zip.NewWriter(&out)
		tarEntry := take(z.Create("fdn-1.4.9-darwin-arm64.tar.gz"))
		gz := gzip.NewWriter(tarEntry)
		tr := tar.NewWriter(gz)
		for _, n := range names {
			if err := tr.WriteHeader(&tar.Header{Name: "bin/" + n, Mode: 0755, Size: int64(len(n)), Typeflag: tar.TypeReg}); err != nil {
				t.Fatal(err)
			}
			if _, err := tr.Write([]byte(n)); err != nil {
				t.Fatal(err)
			}
		}
		if tr.Close() != nil || gz.Close() != nil {
			t.Fatal("tar")
		}
		take(z.Create("release.json"))
		take(z.Create("SHA256SUMS"))
		if err := z.Close(); err != nil {
			t.Fatal(err)
		}
		return out.Bytes()
	}
	names := []string{"agent-service", "agent-identity", "agent-cli", "fdn-service"}
	data := makeZip(names)
	hashes := payloadHashes(data, "1.4.9")
	for _, n := range names {
		if hashes[n] != domain.Hash(n) {
			t.Fatal("wrong executable")
		}
	}
	refuse(t, func() { payloadHashes(makeZip(names[:3]), "1.4.9") })
	refuse(t, func() { payloadHashes(makeZip(append(names, names[0])), "1.4.9") })
	refuse(t, func() { payloadHashes(data, "1.4.8") })
}

func TestPinnedClientSelectsServerOnlyThroughIdentity(t *testing.T) {
	for _, compact := range []bool{false, true} {
		o := sample()
		o.serverOnly = compact
		want := "query.upgrades.context"
		if compact {
			want = "query.upgrades.server"
		}
		ctx, cancel := context.WithTimeout(t.Context(), 3*time.Second)
		cl := api.NewMessageClient("fixture://identity", func(context.Context) (net.Conn, error) {
			one, two := net.Pipe()
			go func() {
				defer one.Close()
				session, err := message.NewSession(ctx, one, func(_ context.Context, r message.Request) ([]byte, error) {
					if r.Operation != want || r.Target != "" || len(r.Query) != 0 || len(r.Payload) != 0 {
						return nil, domain.Fail(domain.Invalid, "unexpected server operation")
					}
					return message.MarshalPayload(domain.UpgradeContext{InstanceID: o.instance, Version: o.version, Commit: o.commit, Agents: []domain.Agent{{ID: o.founder, Active: true, Founder: true, Mode: "manual"}}})
				})
				if err == nil {
					<-session.Done()
				}
			}()
			return two, nil
		})
		cl.Local = true
		v, err := o.serverContext(ctx, cl)
		cl.Close()
		cancel()
		if err != nil || !o.acceptsServer(v) {
			t.Fatal(want, err)
		}
	}
}
