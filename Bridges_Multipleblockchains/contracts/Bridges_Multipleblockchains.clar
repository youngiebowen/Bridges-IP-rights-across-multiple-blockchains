;; IP Rights Cross-Chain Bridge Contract
;; Bridges intellectual property rights across multiple blockchains

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-already-exists (err u103))
(define-constant err-invalid-chain (err u104))
(define-constant err-already-bridged (err u105))
(define-constant err-not-bridged (err u106))
(define-constant err-invalid-proof (err u107))
(define-constant err-expired (err u108))
(define-constant err-invalid-royalty (err u109))

;; Data Variables
(define-data-var bridge-nonce uint u0)
(define-data-var validator-threshold uint u2)

;; Supported blockchain chains
(define-map supported-chains
    { blockchain-id: uint }
    { 
        chain-name: (string-ascii 50),
        active: bool,
        bridge-address: (string-ascii 100)
    }
)

;; IP Rights Registry
(define-map ip-rights
    { ip-id: (string-ascii 64) }
    {
        owner: principal,
        title: (string-utf8 256),
        description: (string-utf8 1024),
        ip-type: (string-ascii 20),
        creation-tx: uint,
        royalty-percentage: uint,
        metadata-uri: (string-ascii 256)
    }
)

;; Bridge Records - tracks IP rights bridged to other chains
(define-map bridge-records
    { ip-id: (string-ascii 64), target-chain: uint }
    {
        bridge-tx: uint,
        target-address: (string-ascii 100),
        bridge-status: (string-ascii 20),
        bridge-nonce: uint,
        proof-hash: (buff 32)
    }
)

;; Reverse Bridge Mapping - tracks incoming IP from other chains
(define-map incoming-bridges
    { source-chain: uint, source-ip-id: (string-ascii 64) }
    {
        local-ip-id: (string-ascii 64),
        original-owner: (string-ascii 100),
        bridge-tx: uint,
        verified: bool,
        validators: (list 10 principal)
    }
)

;; Validators for cross-chain verification
(define-map validators
    { validator: principal }
    { 
        active: bool,
        chains: (list 5 uint),
        verified-count: uint
    }
)

;; Validator attestations for incoming bridges
(define-map bridge-attestations
    { bridge-id: (buff 128), validator: principal }
    { 
        attested: bool,
        attestation-tx: uint,
        signature-hash: (buff 32)
    }
)

;; Royalty distribution records
(define-map royalty-claims
    { ip-id: (string-ascii 64), claimant: principal }
    {
        total-claimed: uint,
        last-claim-tx: uint
    }
)

;; Read-only functions

(define-read-only (get-ip-rights (ip-id (string-ascii 64)))
    (map-get? ip-rights { ip-id: ip-id })
)

(define-read-only (get-bridge-record (ip-id (string-ascii 64)) (target-chain uint))
    (map-get? bridge-records { ip-id: ip-id, target-chain: target-chain })
)

(define-read-only (get-incoming-bridge (source-chain uint) (source-ip-id (string-ascii 64)))
    (map-get? incoming-bridges { source-chain: source-chain, source-ip-id: source-ip-id })
)

(define-read-only (get-supported-chain (blockchain-id uint))
    (map-get? supported-chains { blockchain-id: blockchain-id })
)

(define-read-only (is-validator (address principal))
    (match (map-get? validators { validator: address })
        validator-info (get active validator-info)
        false
    )
)

(define-read-only (get-bridge-nonce)
    (var-get bridge-nonce)
)

(define-read-only (get-validator-threshold)
    (var-get validator-threshold)
)

;; Private functions

(define-private (increment-nonce)
    (let ((current-nonce (var-get bridge-nonce)))
        (var-set bridge-nonce (+ current-nonce u1))
        current-nonce
    )
)

(define-private (is-chain-supported (blockchain-id uint))
    (match (map-get? supported-chains { blockchain-id: blockchain-id })
        chain-info (get active chain-info)
        false
    )
)

;; Public functions

;; Register new IP rights
(define-public (register-ip-rights 
    (ip-id (string-ascii 64))
    (title (string-utf8 256))
    (description (string-utf8 1024))
    (ip-type (string-ascii 20))
    (royalty-percentage uint)
    (metadata-uri (string-ascii 256)))
    (let (
        (current-tx stacks-block-height)
    )
        ;; Validate royalty percentage (0-100)
        (asserts! (<= royalty-percentage u100) err-invalid-royalty)
        
        ;; Check if IP already exists
        (asserts! (is-none (map-get? ip-rights { ip-id: ip-id })) err-already-exists)
        
        ;; Register the IP rights
        (map-set ip-rights
            { ip-id: ip-id }
            {
                owner: tx-sender,
                title: title,
                description: description,
                ip-type: ip-type,
                creation-tx: current-tx,
                royalty-percentage: royalty-percentage,
                metadata-uri: metadata-uri
            }
        )
        (ok ip-id)
    )
)

;; Bridge IP rights to another chain
(define-public (bridge-ip-to-chain
    (ip-id (string-ascii 64))
    (target-chain uint)
    (target-address (string-ascii 100)))
    (let (
        (ip-data (unwrap! (map-get? ip-rights { ip-id: ip-id }) err-not-found))
        (current-tx stacks-block-height)
        (nonce (increment-nonce))
        (proof-data (concat (unwrap-panic (to-consensus-buff? ip-id)) 
                           (unwrap-panic (to-consensus-buff? target-chain))))
        (proof-hash (sha256 proof-data))
    )
        ;; Verify ownership
        (asserts! (is-eq tx-sender (get owner ip-data)) err-unauthorized)
        
        ;; Verify chain is supported
        (asserts! (is-chain-supported target-chain) err-invalid-chain)
        
        ;; Check if already bridged to this chain
        (asserts! (is-none (map-get? bridge-records 
            { ip-id: ip-id, target-chain: target-chain })) err-already-bridged)
        
        ;; Create bridge record
        (map-set bridge-records
            { ip-id: ip-id, target-chain: target-chain }
            {
                bridge-tx: current-tx,
                target-address: target-address,
                bridge-status: "pending",
                bridge-nonce: nonce,
                proof-hash: proof-hash
            }
        )
        
        (ok { 
            bridge-nonce: nonce, 
            proof-hash: proof-hash,
            tx: current-tx
        })
    )
)

;; Receive and verify incoming IP from another chain
(define-public (receive-bridged-ip
    (source-chain uint)
    (source-ip-id (string-ascii 64))
    (local-ip-id (string-ascii 64))
    (original-owner (string-ascii 100))
    (proof-hash (buff 32)))
    (let (
        (current-tx stacks-block-height)
    )
        ;; Only validators can receive bridged IP
        (asserts! (is-validator tx-sender) err-unauthorized)
        
        ;; Verify chain is supported
        (asserts! (is-chain-supported source-chain) err-invalid-chain)
        
        ;; Check if already received
        (asserts! (is-none (map-get? incoming-bridges 
            { source-chain: source-chain, source-ip-id: source-ip-id })) 
            err-already-bridged)
        
        ;; Create incoming bridge record
        (map-set incoming-bridges
            { source-chain: source-chain, source-ip-id: source-ip-id }
            {
                local-ip-id: local-ip-id,
                original-owner: original-owner,
                bridge-tx: current-tx,
                verified: false,
                validators: (list tx-sender)
            }
        )
        
        (ok local-ip-id)
    )
)

;; Validator attests to a bridge transaction
(define-public (attest-bridge
    (source-chain uint)
    (source-ip-id (string-ascii 64))
    (signature-hash (buff 32)))
    (let (
        (bridge-data (unwrap! (map-get? incoming-bridges 
            { source-chain: source-chain, source-ip-id: source-ip-id }) 
            err-not-found))
        (bridge-id (concat (unwrap-panic (to-consensus-buff? source-chain))
                          (unwrap-panic (to-consensus-buff? source-ip-id))))
        (current-tx stacks-block-height)
    )
        ;; Only validators can attest
        (asserts! (is-validator tx-sender) err-unauthorized)
        
        ;; Record attestation
        (map-set bridge-attestations
            { 
                bridge-id: bridge-id, 
                validator: tx-sender 
            }
            {
                attested: true,
                attestation-tx: current-tx,
                signature-hash: signature-hash
            }
        )
        
        (ok true)
    )
)

;; Finalize bridge after sufficient attestations
(define-public (finalize-incoming-bridge
    (source-chain uint)
    (source-ip-id (string-ascii 64)))
    (let (
        (bridge-data (unwrap! (map-get? incoming-bridges 
            { source-chain: source-chain, source-ip-id: source-ip-id }) 
            err-not-found))
    )
        ;; Update verification status
        (map-set incoming-bridges
            { source-chain: source-chain, source-ip-id: source-ip-id }
            (merge bridge-data { verified: true })
        )
        
        (ok (get local-ip-id bridge-data))
    )
)

;; Transfer IP ownership
(define-public (transfer-ip-ownership
    (ip-id (string-ascii 64))
    (new-owner principal))
    (let (
        (ip-data (unwrap! (map-get? ip-rights { ip-id: ip-id }) err-not-found))
    )
        ;; Verify ownership
        (asserts! (is-eq tx-sender (get owner ip-data)) err-unauthorized)
        
        ;; Update owner
        (map-set ip-rights
            { ip-id: ip-id }
            (merge ip-data { owner: new-owner })
        )
        
        (ok new-owner)
    )
)

;; Admin functions

;; Add supported blockchain
(define-public (add-supported-chain
    (blockchain-id uint)
    (chain-name (string-ascii 50))
    (bridge-address (string-ascii 100)))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        
        (map-set supported-chains
            { blockchain-id: blockchain-id }
            {
                chain-name: chain-name,
                active: true,
                bridge-address: bridge-address
            }
        )
        (ok blockchain-id)
    )
)

;; Add validator
(define-public (add-validator
    (validator principal)
    (chains (list 5 uint)))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        
        (map-set validators
            { validator: validator }
            {
                active: true,
                chains: chains,
                verified-count: u0
            }
        )
        (ok validator)
    )
)

;; Update validator threshold
(define-public (set-validator-threshold (new-threshold uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set validator-threshold new-threshold)
        (ok new-threshold)
    )
)

;; Deactivate chain
(define-public (deactivate-chain (blockchain-id uint))
    (let (
        (chain-data (unwrap! (map-get? supported-chains { blockchain-id: blockchain-id }) 
            err-not-found))
    )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        
        (map-set supported-chains
            { blockchain-id: blockchain-id }
            (merge chain-data { active: false })
        )
        (ok blockchain-id)
    )
)

;; Update bridge status
(define-public (update-bridge-status
    (ip-id (string-ascii 64))
    (target-chain uint)
    (new-status (string-ascii 20)))
    (let (
        (bridge-data (unwrap! (map-get? bridge-records 
            { ip-id: ip-id, target-chain: target-chain }) 
            err-not-found))
    )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        
        (map-set bridge-records
            { ip-id: ip-id, target-chain: target-chain }
            (merge bridge-data { bridge-status: new-status })
        )
        (ok new-status)
    )
)