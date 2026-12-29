package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"os"
	"os/exec"
	"os/user"
	"path/filepath"
	"regexp"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/thtpark/fdn/internal/api"
	"github.com/thtpark/fdn/internal/config"
	"github.com/thtpark/fdn/internal/domain"
	"github.com/thtpark/fdn/internal/process"
	"github.com/thtpark/fdn/internal/secure"
	"github.com/thtpark/fdn/internal/upgrade"
)

const platform = "darwin-arm64"

// This is deliberately limited to a previously installed, supervised Founder
// profile. No executable, service label, policy or journal is supplied by the UI.
type profile struct {
	options
	p                                                           upgrade.Policy
	home, prefix, bin, account, uid, label, policy, state, root string
	pins                                                        map[string]string
}

func (m *profile) pin(path string) {
	must(upgrade.CheckProtectedPath(path, uint32(os.Geteuid())), "Unprotected Founder configuration.")
	m.pins[path] = digest(path, false)
}
func (m *profile) unchanged() {
	for path, value := range m.pins {
		must(upgrade.CheckProtectedPath(path, uint32(os.Geteuid())), "Founder service path changed.")
		require(digest(path, false) == value, "Founder configuration changed.")
	}
}
func loadProfile(o options) *profile {
	u := take(user.Current())
	require(runtime.GOOS == "darwin" && runtime.GOARCH == "arm64" &&
		os.Getuid() == os.Geteuid() && os.Getuid() > 0 && u.Uid == strconv.Itoa(os.Getuid()) &&
		os.Getenv("HOME") == u.HomeDir, "Use the original Apple silicon Mac installation account.")
	m := &profile{options: o, home: u.HomeDir, account: u.Username, uid: u.Uid, root: u.HomeDir + "/.foundation", pins: map[string]string{}}
	m.prefix = filepath.Dir(filepath.Dir(o.config))
	require(filepath.IsAbs(o.config) && filepath.Clean(o.config) == o.config && o.config == m.prefix+"/config/agent.json" && m.prefix != "/", "Expected the installed Founder agent configuration.")
	m.bin = m.prefix + "/bin"
	// The private maintenance LaunchAgent selects the previously provisioned policy.
	m.label = "org.foundation.maintenance.founder"
	maintenance := m.definition("maintenance")
	args := maintenance.ProgramArguments
	require(len(args) == 6 && slices.Equal(args[:5], []string{m.bin + "/agent-service", "--config", o.config, "software-worker", "--updater-policy"}) && filepath.IsAbs(args[5]) && filepath.Clean(args[5]) == args[5], "The Founder maintenance service does not match this connection.")
	m.policy = args[5]
	m.pin(m.policy)
	p, e := upgrade.ReadPolicy(m.policy)
	must(e, "Cannot validate the native Founder policy.")
	require(p.Method == "archive" && p.Name == "founder" && p.Role == "agent" && p.TargetID == m.founder && p.InstanceID == m.instance && p.User == m.account && p.Home == m.home && p.Prefix == m.prefix && p.BinaryDir == m.bin && p.ConfigFile == o.config && p.IdentityConfig == m.prefix+"/config/identity.json" && (p.PruneOfficialWorkerBackups == nil || *p.PruneOfficialWorkerBackups), "The supervised Founder profile or single-rollback policy does not match.")
	m.p = p
	m.state = p.StateDir
	for _, path := range []string{m.root, m.state, m.bin} {
		must(upgrade.CheckProtectedPath(path, uint32(os.Geteuid())), "The Founder journal or native updater directory is not protected.")
	}
	for _, path := range []string{p.CAFile, p.ConfigFile, p.IdentityConfig, p.ServiceOptions} {
		m.pin(path)
	}
	require(slices.Equal(m.definition("identity").ProgramArguments, m.arguments("identity")) && slices.Equal(m.definition("runner").ProgramArguments, m.arguments("runner")), "The installed Founder services do not match this profile.")
	// Bind the actual service options consumed by the native stop/start command.
	var svc struct {
		OS, Name, User, Home string
		UID                  int
		Identity             string `json:"identity_definition"`
		Worker               string `json:"worker_definition"`
		IdentityConfig       string `json:"identity_config"`
		WorkerConfig         string `json:"worker_config"`
		IdentityBinary       string `json:"identity_binary"`
		WorkerBinary         string `json:"worker_binary"`
		SocketDir            string `json:"socket_dir"`
	}
	must(json.Unmarshal(take(secure.ReadPublic(p.ServiceOptions, domain.MaxBody)), &svc), "Cannot read the protected Founder service definitions.")
	require(svc.OS == "darwin" && svc.Name == p.Name && svc.UID == os.Getuid() && svc.User == p.User && svc.Home == m.home && svc.SocketDir == m.prefix+"/run" && svc.Identity == m.plist("identity") && svc.Worker == m.plist("runner") && svc.IdentityConfig == p.IdentityConfig && svc.WorkerConfig == p.ConfigFile && svc.IdentityBinary == m.bin+"/agent-identity" && svc.WorkerBinary == m.bin+"/agent-service", "The configured launch agents differ from this connection.")
	w := take(config.LoadWorker(o.config))
	require(w.IdentitySocket == m.prefix+"/run/identity.sock", "A direct connection to this Mac's Founder identity is required.")
	m.unchanged()
	return m
}
func (m *profile) client() *api.Client {
	m.unchanged()
	w := take(config.LoadWorker(m.config))
	require(w.IdentitySocket == m.prefix+"/run/identity.sock", "The identity socket changed.")
	return take(api.NewLocalClient(w))
}
func (m *profile) local(path string, args ...string) []byte {
	ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, path, args...)
	cmd.Env = []string{"HOME=" + m.home, "USER=" + m.account, "LOGNAME=" + m.account, "PATH=/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin", "LC_ALL=C"}
	cmd.Dir = m.home
	cmd.Stdin = bytes.NewReader(nil)
	out := process.NewBuffer(domain.MaxBody)
	cmd.Stdout = out
	err := cmd.Run()
	data, e := out.Bytes()
	must(errors.Join(err, e), "Could not inspect "+filepath.Base(path)+".")
	return data
}

type launchDefinition struct {
	Label            string
	KeepAlive        bool
	ProgramArguments []string
}

func (m *profile) plist(kind string) string {
	return m.home + "/Library/LaunchAgents/org.foundation." + kind + ".founder.plist"
}
func (m *profile) definition(kind string) launchDefinition {
	path := m.plist(kind)
	m.pin(path)
	var d launchDefinition
	must(json.Unmarshal(m.local("/usr/bin/plutil", "-convert", "json", "-o", "-", path), &d), "Cannot read a Founder LaunchAgent.")
	require(d.Label == "org.foundation."+kind+".founder" && d.KeepAlive, "An installed, supervised Founder LaunchAgent is required.")
	return d
}
func (m *profile) arguments(kind string) []string {
	switch kind {
	case "identity":
		return []string{m.bin + "/agent-identity", "--config", m.p.IdentityConfig, "serve"}
	case "runner":
		return []string{m.bin + "/agent-service", "--config", m.config, "serve"}
	case "maintenance":
		return []string{m.bin + "/agent-service", "--config", m.config, "software-worker", "--updater-policy", m.policy}
	default:
		panic(checkFailure{"Unexpected service."})
	}
}
func (m *profile) ordinary(path string, out any, args ...string) {
	var env struct {
		OK   bool
		Data json.RawMessage
	}
	must(json.Unmarshal(m.local(path, args...), &env), "Unexpected local status format.")
	require(env.OK, "Local command failed.")
	must(json.Unmarshal(env.Data, out), "Cannot decode the local status.")
}
func (m *profile) idle() {
	var r struct {
		Pending []json.RawMessage `json:"pending_invocations"`
		Work    struct {
			Mode    string
			Reports *int `json:"pending_reports"`
		}
		Fence struct{ Active *bool } `json:"session_fence"`
	}
	m.ordinary(m.bin+"/agent-cli", &r, "--config", m.config, "--json", "--non-interactive", "work", "status")
	require(r.Pending != nil && len(r.Pending) == 0 && r.Work.Reports != nil && *r.Work.Reports == 0 && r.Work.Mode == "manual" && r.Fence.Active != nil && !*r.Fence.Active, "Founder is busy, has an assistance session or is not in manual mode.")
}
func (m *profile) current(version string) string {
	return m.prefix + "/lib/fdn/fdn-" + version + "-" + platform
}
func (m *profile) running(kind, version string) (string, bool) {
	label := "org.foundation." + kind + ".founder"
	text := string(m.local("/bin/launchctl", "print", "gui/"+m.uid+"/"+label))
	matched := regexp.MustCompile("(?m)^[ \\t]*pid = ([1-9][0-9]*)[ \\t]*$").FindAllStringSubmatch(text, -1)
	if len(matched) != 1 || !strings.Contains(text, "path = "+m.plist(kind)) || !strings.Contains(text, "state = running") {
		return "", false
	}
	pid := matched[0][1]
	who := strings.Fields(string(m.local("/bin/ps", "-ww", "-p", pid, "-o", "uid=,ppid=,command=")))
	args := m.arguments(kind)
	if len(who) < 3 || who[0] != m.uid || who[1] != "1" || strings.Join(who[2:], " ") != strings.Join(args, " ") {
		return "", false
	}
	files := "\n" + string(m.local("/usr/sbin/lsof", "-nP", "-a", "-p", pid, "-Ffn")) + "\n"
	return pid, strings.Contains(files, "\nn"+m.current(version)+"/bin/"+filepath.Base(args[0])+"\n") && (kind != "maintenance" || strings.Contains(files, "\nn"+m.state+"/software-worker.lock\n"))
}
func (m *profile) receiver(version string) (pid string, ok bool) {
	defer func() {
		if v := recover(); v != nil {
			if _, known := v.(checkFailure); !known {
				panic(v)
			}
			pid = ""
			ok = false
		}
	}()
	return m.running("maintenance", version)
}
func (m *profile) verifyProcesses(version string) {
	for _, kind := range []string{"identity", "runner"} {
		_, ok := m.running(kind, version)
		require(ok, "The supervised "+kind+" has not activated the expected release.")
	}
}
func (m *profile) refreshReceiver(priorPID, id string) {
	if _, ok := m.receiver(m.version); ok {
		return
	}
	m.quiet(id)
	pid, active := m.receiver(m.fromVersion)
	require(active && pid == priorPID, "The prior maintenance service changed during verification.")
	mark(m.dir()+"/receiver-start.json", map[string]string{"label": m.label, "old_pid": pid})
	m.unchanged()
	// Only the original user-owned, idle KeepAlive service may receive this signal.
	m.local("/bin/launchctl", "kill", "SIGTERM", "gui/"+m.uid+"/"+m.label)
	for i := 0; i < 55; i++ {
		time.Sleep(time.Second)
		if fresh, ok := m.receiver(m.version); ok && fresh != pid {
			mark(m.dir()+"/receiver-verified.json", map[string]string{"label": m.label, "new_pid": fresh})
			return
		}
	}
	panic(checkFailure{"The Founder maintenance service has not activated the new release."})
}
