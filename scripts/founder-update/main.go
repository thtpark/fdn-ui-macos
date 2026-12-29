// FoundationFounderUpdate runs as the original logged-in account. Delegated
// rollouts cannot target the issuing Founder. The helper uses the same native
// Handle entry point as agent-service's upgrade-helper, with a distinct signed
// Founder permit and the same pre-shutdown lease, backup and service checks.
package main

import (
	"context"
	"encoding/json"
	"flag"
	"io"
	"os"
	"os/signal"
	"path/filepath"
	"regexp"
	"syscall"
	"time"

	"github.com/thtpark/fdn/internal/api"
	"github.com/thtpark/fdn/internal/backup"
	"github.com/thtpark/fdn/internal/domain"
	"github.com/thtpark/fdn/internal/message"
	"github.com/thtpark/fdn/internal/secure"
	"github.com/thtpark/fdn/internal/upgrade"
)

type options struct {
	mode, config, instance, founder, fromVersion, fromCommit, version, commit string
	generation                                                                int64
	serverOnly                                                                bool
}

func (o options) validate() {
	require(o.mode == "precheck" || o.mode == "apply" || o.mode == "status", "Invalid Founder update action.")
	require(o.generation > 0 && domain.ValidOperation(o.instance) && domain.ValidOperation(o.founder) && o.instance != o.founder, "Invalid Founder binding.")
	hash := regexp.MustCompile("^[0-9a-f]{40}$")
	require(hash.MatchString(o.commit) && hash.MatchString(o.fromCommit), "Invalid release commit.")
	// Validate both versions independently. They become journal path components.
	mustVersion := func(v string) {
		cmp, err := upgrade.CompareVersion(v, v)
		require(err == nil && cmp == 0, "Invalid release version.")
	}
	mustVersion(o.version)
	mustVersion(o.fromVersion)
	cmp := take(upgrade.CompareVersion(o.version, o.fromVersion))
	require((cmp > 0 && o.fromCommit != o.commit) || (o.mode == "status" && cmp == 0 && o.fromCommit == o.commit), "The update must advance the installed version.")
}

type checkFailure struct{ message string }

func require(ok bool, message string) {
	if !ok {
		panic(checkFailure{message})
	}
}
func must(err error, message string) { require(err == nil, message) }
func take[T any](v T, err error) T {
	must(err, "Could not validate protected local evidence. Check the Founder profile.")
	return v
}
func emit(phase, message string) {
	_ = json.NewEncoder(os.Stdout).Encode(map[string]any{"phase": phase, "message": message})
}

func (o options) acceptsServer(v domain.UpgradeContext) bool {
	if o.serverOnly {
		if len(v.Agents) != 1 {
			return false
		}
		me := v.Agents[0]
		if me.ID != o.founder || !me.Founder || !me.Active || me.Banned || me.Mode != "manual" {
			return false
		}
	}
	return v.InstanceID == o.instance && ((v.Version == o.version && v.Commit == o.commit) || (o.mode == "precheck" && v.Version == o.fromVersion && v.Commit == o.fromCommit))
}

// The pinned 0.3.93 SDK knows UpgradeContext but predates the compact
// selector. Send only its fixed, read-only operation over the same local
// identity connection. An older identity must reject it without fallback.
func (o options) serverContext(ctx context.Context, cl *api.Client) (domain.UpgradeContext, error) {
	if !o.serverOnly {
		return api.Call[domain.UpgradeContext](ctx, cl, "GET", "/v1/upgrades/context", nil)
	}
	var out domain.UpgradeContext
	raw, err := cl.Message(ctx, message.Request{Operation: "query.upgrades.server"})
	if err != nil {
		return out, err
	}
	err = message.UnmarshalPayload(raw, &out)
	return out, err
}

func (m *profile) authority(cl *api.Client) {
	ctx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
	defer cancel()
	status, err := cl.LocalStatus(ctx)
	must(err, "The Founder identity is unavailable.")
	id := status.Identity
	require(status.Connected && status.Ready && id.AgentID == m.founder && id.InstanceID == m.instance && id.DeviceID == "" && id.State == "active" && id.Generation == m.generation, "Use the original enrolled Founder on this Mac.")
	me, err := api.Call[domain.Agent](ctx, cl, "GET", "/v1/me", nil)
	must(err, "Cannot verify the authenticated Founder.")
	require(me.ID == m.founder && me.Founder && me.Active && !me.Banned && me.Mode == "manual", "An active, manual Founder is required.")
	inv, err := m.serverContext(ctx, cl)
	must(err, "Cannot verify the Foundation server.")
	require(m.acceptsServer(inv), "The server is not running the expected Foundation release.")
	var inbox domain.SoftwareMailboxReply
	must(cl.Request(ctx, "GET", "/v1/software-preflight-requests", nil, &inbox.Preflights), "Cannot confirm pending software checks.")
	must(cl.Request(ctx, "GET", "/v1/software-requests", nil, &inbox.Deployments), "Cannot confirm pending software requests.")
	require(len(inbox.Preflights) == 0 && len(inbox.Deployments) == 0, "Another software request is pending.")
}

func (m *profile) native(action, id string, permit *domain.UpgradePermit) domain.UpgradeNativeReply {
	m.unchanged()
	require(m.mode == "apply" || action == "inspect" || action == "status", "Inspection cannot submit a Founder request.")
	ctx := context.Background()
	if action != "prepare" && action != "apply" {
		var cancel context.CancelFunc
		ctx, cancel = context.WithTimeout(ctx, 6*time.Minute)
		defer cancel()
	}
	reply, err := upgrade.NewNative(m.p).Handle(ctx, domain.UpgradeNativeRequest{Action: action, ID: id, Permit: permit})
	if err != nil {
		panic(checkFailure{"Founder " + action + " stopped (" + string(domain.AsFault(err).Code) + "). Check the original receipt."})
	}
	return reply
}
func (m *profile) inspect(version, commit string) domain.UpgradeNativeReply {
	view := m.native("inspect", domain.NewID("inspect"), nil)
	c := view.Challenge
	require(view.State == "observed" && view.Error == nil && view.Version == version && view.Commit == commit && c != nil && c.ID == "" && c.Nonce == "" && c.ExpiresAt == 0, "Unexpected native Founder inventory.")
	m.challenge(*c, version, commit)
	return view
}

func (m *profile) verify(r record) {
	a := r.Permit
	c := a.Proposal.Challenge
	if m.fromVersion != m.version {
		m.challenge(c, m.fromVersion, m.fromCommit)
	}
	m.approval(m.dir(), r, m.version, m.commit)
	result := m.native("status", c.ID, nil)
	m.coldBackup(a, result, "verified")
	prep := read[domain.UpgradeNativeReply](m.dir() + "/prepared.json")
	checkResult(a, prep, "prepared")
	require(prep.BackupSHA256 == result.BackupSHA256, "The retained Founder rollback changed after activation.")
	m.installed(a)
	m.verifyProcesses(m.version)
	cl := m.client()
	defer cl.Close()
	m.authority(cl)
	m.idle()
	m.quiet(c.ID)
}

func (m *profile) report() {
	_, ok := m.receiver(m.version)
	require(ok, "Founder maintenance activation remains unconfirmed.")
	view := m.inspect(m.version, m.commit)
	count, protected, current, valid := upgrade.ParseRollbackInventory(view.Code)
	require(valid && count == 1 && current, "The installation needs review. A single current rollback was not confirmed.")
	_ = json.NewEncoder(os.Stdout).Encode(map[string]any{
		"phase": "verified", "message": "Founder and rollback verified.", "version": m.version, "commit": m.commit,
		"official_rollbacks": count, "protected_archives": protected, "current_rollback": current,
	})
}

func (m *profile) run() {
	if m.mode == "status" {
		emit("verifying", "Checking the original Founder receipt.")
		r := m.receipt(m.dir(), m.version, m.commit)
		m.verify(r)
		m.report()
		return
	}
	require(absent(m.dir()) && absent(m.current(m.version)), "A Founder update record or release already exists. Inspect its status.")
	emit("checking", "Checking the Founder, prior rollback and release.")
	cl := m.client()
	defer cl.Close()
	m.authority(cl)
	previous := m.receipt(m.previous(), m.fromVersion, m.fromCommit)
	m.installed(previous.Permit)
	m.verifyProcesses(m.fromVersion)
	pid, active := m.receiver(m.fromVersion)
	require(active, "Could not confirm the current Founder maintenance service.")
	m.idle()
	m.quiet("")
	m.inspect(m.fromVersion, m.fromCommit)
	release, err := upgrade.NewCatalog().Published(context.Background(), m.version, platform)
	must(err, "Cannot reach the official release catalog.")
	require(release.Version == m.version && release.Commit == m.commit && release.Platform == platform, "The published Mac package changed after selection.")
	must(upgrade.ValidateRelease(release), "The Mac package is not an official stable release.")
	if m.mode == "precheck" {
		emit("ready", "Founder is ready.")
		return
	}
	guard, err := secure.Acquire(m.state + "/internal-updater.lock")
	must(err, "The internal software updater is busy.")
	defer guard.Close()
	m.quiet("")
	m.authority(cl)
	m.idle()
	// A new private journal can be created exactly once for this release.
	// A failed or ambiguous attempt is status-only, even after the UI exits.
	dir := m.dir()
	must(os.Mkdir(dir, 0700), "Prior Founder request exists. Inspect its status.")
	must(secure.SyncDir(filepath.Dir(dir)), "Could not persist the Founder journal.")
	id := domain.NewID("upgrade") + ".founder"
	mark(dir+"/challenge-start.json", map[string]string{"id": id})
	recipient, err := backup.Keygen(dir + "/recovery.agekey")
	must(err, "Cannot create a fresh Founder recovery key.")
	require(recipient != previous.Permit.Proposal.BackupRecipient, "The recovery key was reused.")
	plan := m.native("challenge", id, nil)
	require(plan.State == "planned" && plan.Challenge != nil && plan.Challenge.ID == id, "Unexpected Founder challenge.")
	c := *plan.Challenge
	m.challenge(c, m.fromVersion, m.fromCommit)
	now := time.Now().Unix()
	require(c.ExpiresAt > now+30 && c.ExpiresAt <= now+900, "The Founder challenge expired.")
	q := domain.UpgradeAuthorizationRequest{Command: domain.Command{OperationID: id + ".authorize"}, Proposal: domain.UpgradeProposal{
		Challenge: c, Release: release, BackupRecipient: recipient, Reason: "Founder requested the selected official release from the Mac app after server verification.",
	}}
	must(upgrade.ValidateProposal(q.Proposal), "Invalid Founder upgrade proposal.")
	mark(dir+"/authorization-request.json", q)
	m.authority(cl)
	ctx, cancel := context.WithTimeout(context.Background(), time.Minute)
	defer cancel()
	a, err := api.Call[domain.UpgradePermit](ctx, cl, "POST", "/v1/upgrades/authorize", q)
	must(err, "The Founder approval was not confirmed. Preserve the original request.")
	r := record{Request: q, Permit: a}
	m.approval(dir, r, m.version, m.commit)
	must(upgrade.VerifyPermit(a, take(secure.ReadPublic(m.p.CAFile, domain.MaxBody)), time.Now()), "Cannot confirm a current Founder permit.")
	mark(dir+"/approval.json", r)
	cl.Close()
	m.idle()
	m.quiet(id)
	emit("preparing", "Preparing an encrypted Founder rollback.")
	mark(dir+"/prepare-start.json", map[string]string{"id": id})
	prepared := m.native("prepare", id, &a)
	m.coldBackup(a, prepared, "prepared")
	mark(dir+"/prepared.json", prepared)
	m.approval(dir, r, m.version, m.commit)
	emit("installing", "Installing the selected Founder release.")
	mark(dir+"/apply-start.json", map[string]string{"id": id})
	result := m.native("apply", id, &a)
	checkResult(a, result, "verified")
	require(prepared.BackupSHA256 == result.BackupSHA256, "The Founder rollback changed during installation.")
	mark(dir+"/verified.json", result)
	emit("verifying", "Checking Founder processes, identity and rollback.")
	m.verify(r)
	m.refreshReceiver(pid, id)
	m.verifyProcesses(m.version)
	mark(dir+"/complete.json", map[string]string{"commit": m.commit, "id": id})
	m.report()
}

func main() {
	// A window closing its progress pipe must not interrupt a cold installation.
	signal.Ignore(syscall.SIGPIPE)
	syscall.Umask(0077)
	defer func() {
		if v := recover(); v != nil {
			msg := "Unexpected Founder update failure. Check the original receipt."
			if e, ok := v.(checkFailure); ok {
				msg = e.message
			}
			emit("failed", msg)
			os.Exit(1)
		}
	}()
	var o options
	flags := flag.NewFlagSet("FoundationFounderUpdate", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	flags.StringVar(&o.mode, "mode", "", "precheck, apply or status")
	flags.StringVar(&o.config, "config", "", "active Founder configuration")
	flags.StringVar(&o.instance, "instance", "", "Foundation identity")
	flags.StringVar(&o.founder, "founder", "", "Founder identity")
	flags.Int64Var(&o.generation, "generation", 0, "Founder generation")
	flags.StringVar(&o.fromVersion, "from-version", "", "local release")
	flags.StringVar(&o.fromCommit, "from-commit", "", "local commit")
	flags.StringVar(&o.version, "version", "", "selected release")
	flags.StringVar(&o.commit, "commit", "", "selected commit")
	flags.BoolVar(&o.serverOnly, "server-only", false, "verify only Foundation and the authenticated Founder")
	must(flags.Parse(os.Args[1:]), "Unexpected Founder update arguments.")
	require(flags.NArg() == 0, "Unexpected Founder update arguments.")
	o.validate()
	loadProfile(o).run()
}
