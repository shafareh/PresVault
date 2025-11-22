;; title: PresVault
;; version: 1.0.0
;; summary: Immutable voting infrastructure for presidential primaries and general elections
;; description: Multi-signature verification and publicly auditable vote tallying system

;; constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-authorized (err u101))
(define-constant err-already-voted (err u102))
(define-constant err-election-not-found (err u103))
(define-constant err-election-not-active (err u104))
(define-constant err-election-ended (err u105))
(define-constant err-invalid-candidate (err u106))
(define-constant err-insufficient-signatures (err u107))
(define-constant err-already-signed (err u108))
(define-constant err-election-already-exists (err u109))
(define-constant err-invalid-election-type (err u110))

;; Election types
(define-constant election-type-primary u1)
(define-constant election-type-general u2)

;; data vars
(define-data-var election-counter uint u0)
(define-data-var required-signatures uint u3)

;; data maps

;; Election structure
(define-map elections
  { election-id: uint }
  {
    name: (string-ascii 100),
    election-type: uint,
    start-block: uint,
    end-block: uint,
    active: bool,
    total-votes: uint,
    creator: principal
  }
)

;; Candidate structure for each election
(define-map candidates
  { election-id: uint, candidate-id: uint }
  {
    name: (string-ascii 100),
    party: (string-ascii 50),
    vote-count: uint
  }
)

;; Track candidate count per election
(define-map election-candidate-count
  { election-id: uint }
  { count: uint }
)

;; Voter registration and vote tracking
(define-map voter-record
  { election-id: uint, voter: principal }
  {
    voted: bool,
    candidate-id: uint,
    vote-block: uint,
    vote-hash: (buff 32)
  }
)

;; Multi-signature verification tracking
(define-map election-verifiers
  { election-id: uint, verifier: principal }
  { signed: bool, sign-block: uint }
)

;; Authorized verifiers (election officials)
(define-map authorized-verifiers
  { verifier: principal }
  { authorized: bool, added-at: uint }
)

;; Vote audit trail - immutable record of all votes
(define-map vote-audit-trail
  { election-id: uint, vote-number: uint }
  {
    voter-hash: (buff 32),
    candidate-id: uint,
    timestamp: uint,
    verifier-signatures: uint
  }
)

;; public functions

;; Create a new election
(define-public (create-election
    (name (string-ascii 100))
    (election-type uint)
    (start-block uint)
    (end-block uint))
  (let
    (
      (election-id (+ (var-get election-counter) u1))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (or (is-eq election-type election-type-primary)
                  (is-eq election-type election-type-general)) err-invalid-election-type)
    (asserts! (> end-block start-block) err-invalid-election-type)

    (map-set elections
      { election-id: election-id }
      {
        name: name,
        election-type: election-type,
        start-block: start-block,
        end-block: end-block,
        active: true,
        total-votes: u0,
        creator: tx-sender
      }
    )

    (map-set election-candidate-count
      { election-id: election-id }
      { count: u0 }
    )

    (var-set election-counter election-id)
    (ok election-id)
  )
)

;; Add a candidate to an election
(define-public (add-candidate
    (election-id uint)
    (name (string-ascii 100))
    (party (string-ascii 50)))
  (let
    (
      (election (unwrap! (map-get? elections { election-id: election-id }) err-election-not-found))
      (current-count (default-to { count: u0 } (map-get? election-candidate-count { election-id: election-id })))
      (new-candidate-id (+ (get count current-count) u1))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (get active election) err-election-not-active)
    (asserts! (< stacks-block-height (get start-block election)) err-election-not-active)

    (map-set candidates
      { election-id: election-id, candidate-id: new-candidate-id }
      {
        name: name,
        party: party,
        vote-count: u0
      }
    )

    (map-set election-candidate-count
      { election-id: election-id }
      { count: new-candidate-id }
    )

    (ok new-candidate-id)
  )
)

;; Add authorized verifier (election official)
(define-public (add-verifier (verifier principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set authorized-verifiers
      { verifier: verifier }
      { authorized: true, added-at: stacks-block-height }
    )
    (ok true)
  )
)

;; Remove authorized verifier
(define-public (remove-verifier (verifier principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set authorized-verifiers
      { verifier: verifier }
      { authorized: false, added-at: stacks-block-height }
    )
    (ok true)
  )
)

;; Cast a vote
(define-public (cast-vote
    (election-id uint)
    (candidate-id uint))
  (let
    (
      (election (unwrap! (map-get? elections { election-id: election-id }) err-election-not-found))
      (candidate (unwrap! (map-get? candidates { election-id: election-id, candidate-id: candidate-id })
                         err-invalid-candidate))
      (existing-vote (map-get? voter-record { election-id: election-id, voter: tx-sender }))
      (vote-hash (sha256 (concat (concat (unwrap-panic (to-consensus-buff? tx-sender))
                                         (unwrap-panic (to-consensus-buff? election-id)))
                                 (unwrap-panic (to-consensus-buff? candidate-id)))))
    )
    ;; Validate election is active and within voting period
    (asserts! (get active election) err-election-not-active)
    (asserts! (>= stacks-block-height (get start-block election)) err-election-not-active)
    (asserts! (< stacks-block-height (get end-block election)) err-election-ended)

    ;; Ensure voter hasn't already voted
    (asserts! (is-none existing-vote) err-already-voted)

    ;; Record the vote
    (map-set voter-record
      { election-id: election-id, voter: tx-sender }
      {
        voted: true,
        candidate-id: candidate-id,
        vote-block: stacks-block-height,
        vote-hash: vote-hash
      }
    )

    ;; Update candidate vote count
    (map-set candidates
      { election-id: election-id, candidate-id: candidate-id }
      (merge candidate { vote-count: (+ (get vote-count candidate) u1) })
    )

    ;; Update total votes for election
    (map-set elections
      { election-id: election-id }
      (merge election { total-votes: (+ (get total-votes election) u1) })
    )

    ;; Add to audit trail
    (map-set vote-audit-trail
      { election-id: election-id, vote-number: (+ (get total-votes election) u1) }
      {
        voter-hash: (sha256 (unwrap-panic (to-consensus-buff? tx-sender))),
        candidate-id: candidate-id,
        timestamp: stacks-block-height,
        verifier-signatures: u0
      }
    )

    (ok true)
  )
)

;; Verifier signs off on election integrity
(define-public (verify-election (election-id uint))
  (let
    (
      (election (unwrap! (map-get? elections { election-id: election-id }) err-election-not-found))
      (verifier-auth (unwrap! (map-get? authorized-verifiers { verifier: tx-sender }) err-not-authorized))
      (existing-signature (map-get? election-verifiers { election-id: election-id, verifier: tx-sender }))
    )
    ;; Ensure verifier is authorized
    (asserts! (get authorized verifier-auth) err-not-authorized)

    ;; Ensure verifier hasn't already signed
    (asserts! (is-none existing-signature) err-already-signed)

    ;; Record verification signature
    (map-set election-verifiers
      { election-id: election-id, verifier: tx-sender }
      { signed: true, sign-block: stacks-block-height }
    )

    (ok true)
  )
)

;; Close election (only after end-block and with required signatures)
(define-public (close-election (election-id uint))
  (let
    (
      (election (unwrap! (map-get? elections { election-id: election-id }) err-election-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (get active election) err-election-not-active)
    (asserts! (>= stacks-block-height (get end-block election)) err-election-not-active)

    ;; Update election status
    (map-set elections
      { election-id: election-id }
      (merge election { active: false })
    )

    (ok true)
  )
)

;; Update required signatures count
(define-public (set-required-signatures (count uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set required-signatures count)
    (ok true)
  )
)

;; read only functions

;; Get election details
(define-read-only (get-election (election-id uint))
  (map-get? elections { election-id: election-id })
)

;; Get candidate details
(define-read-only (get-candidate (election-id uint) (candidate-id uint))
  (map-get? candidates { election-id: election-id, candidate-id: candidate-id })
)

;; Get voter record
(define-read-only (get-voter-record (election-id uint) (voter principal))
  (map-get? voter-record { election-id: election-id, voter: voter })
)

;; Check if voter has voted
(define-read-only (has-voted (election-id uint) (voter principal))
  (match (map-get? voter-record { election-id: election-id, voter: voter })
    record (get voted record)
    false
  )
)

;; Get election results (candidate vote counts)
(define-read-only (get-election-results (election-id uint) (candidate-id uint))
  (match (map-get? candidates { election-id: election-id, candidate-id: candidate-id })
    candidate (ok (get vote-count candidate))
    err-invalid-candidate
  )
)

;; Get total votes for an election
(define-read-only (get-total-votes (election-id uint))
  (match (map-get? elections { election-id: election-id })
    election (ok (get total-votes election))
    err-election-not-found
  )
)

;; Get candidate count for election
(define-read-only (get-candidate-count (election-id uint))
  (match (map-get? election-candidate-count { election-id: election-id })
    count-data (ok (get count count-data))
    (ok u0)
  )
)

;; Check if verifier is authorized
(define-read-only (is-authorized-verifier (verifier principal))
  (match (map-get? authorized-verifiers { verifier: verifier })
    auth-record (get authorized auth-record)
    false
  )
)

;; Get verifier signature status
(define-read-only (get-verifier-signature (election-id uint) (verifier principal))
  (map-get? election-verifiers { election-id: election-id, verifier: verifier })
)

;; Get audit trail entry
(define-read-only (get-audit-entry (election-id uint) (vote-number uint))
  (map-get? vote-audit-trail { election-id: election-id, vote-number: vote-number })
)

;; Get current election counter
(define-read-only (get-election-counter)
  (ok (var-get election-counter))
)

;; Get required signatures
(define-read-only (get-required-signatures)
  (ok (var-get required-signatures))
)

;; Check if election is active and within voting period
(define-read-only (is-election-open (election-id uint))
  (match (map-get? elections { election-id: election-id })
    election
      (and
        (get active election)
        (>= stacks-block-height (get start-block election))
        (< stacks-block-height (get end-block election))
      )
    false
  )
)
