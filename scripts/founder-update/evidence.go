package main

import (
	"archive/tar"
	"archive/zip"
	"bytes"
	"compress/gzip"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"github.com/thtpark/fdn/internal/backup"
	"github.com/thtpark/fdn/internal/domain"
	"github.com/thtpark/fdn/internal/secure"
	"github.com/thtpark/fdn/internal/upgrade"
)

type record struct {
	Request domain.UpgradeAuthorizationRequest
	Permit  domain.UpgradePermit
}
type job struct {
	Permit domain.UpgradePermit
	State  string
	Digest string `json:"backup_sha256"`
	Fence  string `json:"session_fence_sha256"`
}

func absent(path string) bool { _, err := os.Lstat(path); return errors.Is(err, os.ErrNotExist) }
func mark(path string, v any) {
	data := take(json.MarshalIndent(v, "", "  "))
	must(secure.Create(path, append(data, '\n')), "Cannot create a new private Founder receipt. Preserve the original request.")
}
func read[T any](path string) T {
	must(upgrade.CheckProtectedPath(path, uint32(os.Geteuid())), "The Founder receipt is missing or not protected.")
	var v T
	must(json.Unmarshal(take(secure.Read(path, domain.MaxBody)), &v), "Cannot validate the Founder receipt.")
	return v
}
func digest(path string, private bool) string {
	f := take(os.OpenFile(path, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0))
	defer f.Close()
	info := take(f.Stat())
	stat, ok := info.Sys().(*syscall.Stat_t)
	require(ok && info.Mode().IsRegular() && stat.Uid == uint32(os.Geteuid()) && stat.Nlink == 1 && info.Size() > 0 && info.Mode().Perm()&0022 == 0 && (!private || info.Mode().Perm()&0077 == 0), "Unprotected Founder file.")
	sum := sha256.New()
	n := take(io.Copy(sum, f))
	after := take(os.Lstat(path))
	require(n == info.Size() && after.Size() == n && after.ModTime() == info.ModTime() && os.SameFile(info, after), "Founder file changed during verification.")
	return hex.EncodeToString(sum.Sum(nil))
}

func (m *profile) dir() string        { return m.root + "/direct-" + m.version }
func (m *profile) previous() string   { return m.root + "/direct-" + m.fromVersion }
func (m *profile) policyHash() string { return domain.Hash(string(take(json.Marshal(m.p)))) }
func (m *profile) challenge(c domain.UpgradeChallenge, version, commit string) {
	require(c.Role == "agent" && c.TargetID == m.founder && c.InstanceID == m.instance && c.Generation == m.generation && c.Generation > 0 && c.CurrentVersion == version && c.CurrentCommit == commit && c.PolicySHA256 == m.policyHash(), "Founder identity, native profile or source changed.")
}

func (m *profile) signed(a domain.UpgradePermit) {
	c := a.Proposal.Challenge
	m.challenge(c, c.CurrentVersion, c.CurrentCommit)
	require(domain.ValidOperation(c.ID) && a.ActorID == m.founder && a.ActorGeneration == m.generation && a.Proposal.Release.Platform == platform && a.IssuedAt > 0 && a.IssuedAt <= c.ExpiresAt, "The Founder permit does not match this installation.")
	// Historical verification cannot authorize a new action. The native prepare
	// path separately requires a live permit and fresh start lease.
	must(upgrade.VerifyPermit(a, take(secure.ReadPublic(m.p.CAFile, domain.MaxBody)), time.Unix(a.IssuedAt, 0)), "The Founder receipt signature is invalid.")
}
func (m *profile) approval(dir string, r record, version, commit string) {
	a := r.Permit
	m.signed(a)
	require(a.Proposal.Release.Version == version && a.Proposal.Release.Commit == commit && r.Request.Proposal == a.Proposal && r.Request.OperationID == a.Proposal.Challenge.ID+".authorize" && r.Request.MaintenanceID == "", "The signed Founder request changed.")
	require(take(backup.PublicRecipient(dir+"/recovery.agekey")) == a.Proposal.BackupRecipient, "The recovery key does not match the signed Founder request.")
}
func checkResult(a domain.UpgradePermit, v domain.UpgradeNativeReply, phase string) {
	c, r := a.Proposal.Challenge, a.Proposal.Release
	require(v.State == phase && v.Error == nil && domain.ValidHash(v.BackupSHA256), "The original native receipt is incomplete.")
	if phase == "prepared" {
		require(v.Version == c.CurrentVersion && v.Commit == c.CurrentCommit, "The prepared Founder source changed.")
	} else {
		require(phase == "verified" && v.Version == r.Version && v.Commit == r.Commit && v.ResumeSafe, "Founder activation did not pass service and session checks.")
	}
}
func (m *profile) coldBackup(a domain.UpgradePermit, reply domain.UpgradeNativeReply, phase string) {
	checkResult(a, reply, phase)
	c := a.Proposal.Challenge
	require(domain.ValidOperation(c.ID), "Invalid native archive identity.")
	folder := m.state + "/" + c.ID
	j := read[job](folder + "/job.json")
	require(read[domain.UpgradeChallenge](folder+"/challenge.json") == c && j.Permit == a && j.State == phase && domain.ValidHash(j.Fence) && j.Digest == reply.BackupSHA256 && digest(folder+"/before-upgrade.tar.age", true) == j.Digest, "The encrypted Founder rollback or its receipt changed.")
}
func (m *profile) receipt(dir, version, commit string) record {
	r := read[record](dir + "/approval.json")
	m.approval(dir, r, version, commit)
	prepared := read[domain.UpgradeNativeReply](dir + "/prepared.json")
	verified := read[domain.UpgradeNativeReply](dir + "/verified.json")
	completion := read[map[string]string](dir + "/complete.json")
	checkResult(r.Permit, prepared, "prepared")
	require(completion["id"] == r.Permit.Proposal.Challenge.ID && completion["commit"] == commit && prepared.BackupSHA256 == verified.BackupSHA256, "Incomplete Founder installation. Keep the original records.")
	m.coldBackup(r.Permit, verified, "verified")
	return r
}

// Compare the installed binaries with the ZIP covered by the signed permit,
// rather than trusting a self-reported --version. Never extract an arbitrary path.
func (m *profile) installed(a domain.UpgradePermit) {
	release := a.Proposal.Release
	base := m.current(release.Version)
	require(take(filepath.EvalSymlinks(m.prefix+"/lib/fdn/current")) == base, "The active Founder installation differs from the approved source.")
	location := m.state + "/" + a.Proposal.Challenge.ID + "/release.zip"
	raw := take(secure.Read(location, upgrade.MaxBundleBytes))
	require(int64(len(raw)) == release.BundleBytes && domain.Hash(string(raw)) == release.BundleSHA256, "The retained package differs from the authorized ZIP.")
	hashes := payloadHashes(raw, release.Version)
	for name, sum := range hashes {
		dst := take(filepath.EvalSymlinks(m.bin + "/" + name))
		require(dst == base+"/bin/"+name, "Unexpected Founder binary path.")
		must(upgrade.CheckProtectedPath(dst, uint32(os.Geteuid())), "Unprotected Founder executable.")
		require(digest(dst, false) == sum, "A Founder binary differs from the approved package.")
		var info struct{ Version, Commit string }
		m.ordinary(dst, &info, "--version")
		require(info.Version == release.Version && info.Commit == release.Commit, "The executable did not report the approved source.")
	}
}
func payloadHashes(raw []byte, version string) map[string]string {
	z := take(zip.NewReader(bytes.NewReader(raw), int64(len(raw))))
	require(len(z.File) == 3, "Unexpected Mac archive contents.")
	hashes := map[string]string{}
	for _, e := range z.File {
		if e.Name != "fdn-"+version+"-"+platform+".tar.gz" {
			continue
		}
		require(e.Mode().IsRegular() && e.UncompressedSize64 <= uint64(upgrade.MaxBundleBytes) && len(hashes) == 0, "Unexpected Mac payload.")
		stream := take(e.Open())
		defer stream.Close()
		gz := take(gzip.NewReader(io.LimitReader(stream, upgrade.MaxBundleBytes)))
		defer gz.Close()
		tr := tar.NewReader(io.LimitReader(gz, 2*upgrade.MaxBundleBytes))
		for {
			file, err := tr.Next()
			if err == io.EOF {
				break
			}
			must(err, "Cannot read the official release archive.")
			switch file.Name {
			case "bin/agent-cli", "bin/agent-service", "bin/agent-identity", "bin/fdn-service":
				name := filepath.Base(file.Name)
				require(file.Typeflag == tar.TypeReg && file.Size > 0 && file.Size <= upgrade.MaxBundleBytes && hashes[name] == "", "Unexpected executable in the release.")
				sum := sha256.New()
				require(take(io.Copy(sum, tr)) == file.Size, "Incomplete release binary.")
				hashes[name] = hex.EncodeToString(sum.Sum(nil))
			}
		}
	}
	require(len(hashes) == 4, "Missing Founder binaries.")
	return hashes
}

// Some older installer versions did not persist completion. A superseded
// receipt cannot be used to install or delete anything. It is historical only
// if the matching signed, verified successor started from that exact release.
func (m *profile) superseded(name string, j job, jobs map[string]job) bool {
	a := j.Permit
	if j.State != "installing" || a.ExpiresAt >= time.Now().Unix() || a.Proposal.Challenge.ID != name || !absent(m.state+"/"+name+"/before-upgrade.tar.age") {
		return false
	}
	if take(upgrade.CompareVersion(a.Proposal.Release.Version, m.fromVersion)) >= 0 {
		return false
	}
	m.signed(a)
	for _, next := range jobs {
		b := next.Permit
		c := b.Proposal.Challenge
		if next.State == "verified" && b.IssuedAt > a.IssuedAt && c.CurrentVersion == a.Proposal.Release.Version && c.CurrentCommit == a.Proposal.Release.Commit && domain.ValidHash(next.Digest) && domain.ValidHash(next.Fence) {
			m.signed(b)
			return true
		}
	}
	return false
}
func (m *profile) quiet(except string) {
	m.unchanged()
	entries := take(os.ReadDir(m.state))
	jobs := map[string]job{}
	for _, entry := range entries {
		name := entry.Name()
		require(!strings.HasSuffix(name, "-inflight.json") && entry.Type()&os.ModeSymlink == 0, "Unacknowledged native maintenance or uncertain record.")
		if !entry.IsDir() || name == except {
			continue
		}
		path := m.state + "/" + name + "/job.json"
		if absent(path) {
			continue
		}
		if strings.HasPrefix(name, "internal-") {
			j := read[struct {
				Result *domain.SoftwareResult
				Permit struct{ ID, Signature string }
			}](path)
			require(j.Result != nil && j.Result.PermitID == j.Permit.ID && j.Result.PermitSHA256 == domain.Hash(j.Permit.Signature) && string(take(secure.Read(m.state+"/"+name+"/ack", 4096))) == j.Result.PermitSHA256, "An internal software update is unsettled.")
			continue
		}
		j := read[job](path)
		require(j.Permit.Proposal.Challenge.ID == name && read[domain.UpgradeChallenge](m.state+"/"+name+"/challenge.json") == j.Permit.Proposal.Challenge, "Unexpected native maintenance record.")
		jobs[name] = j
	}
	for name, j := range jobs {
		require(j.State == "verified" || m.superseded(name, j, jobs), "A prior native installation remains unresolved.")
	}
}
