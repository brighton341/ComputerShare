;; ComputeShare - Distributed Computing Resource Marketplace

(define-constant network-operator tx-sender)
(define-constant err-operator-only (err u100))
(define-constant err-inadequate-resources (err u101))
(define-constant err-tx-failure (err u102))
(define-constant err-rate-invalid (err u103))
(define-constant err-quantity-invalid (err u104))
(define-constant err-fee-invalid (err u105))
(define-constant err-liquidation-failed (err u106))
(define-constant err-self-transaction (err u107))
(define-constant err-capacity-overflow (err u108))
(define-constant err-capacity-invalid (err u109))
(define-constant err-transfer-failed (err u110))

(define-data-var compute-unit-rate uint u100)
(define-data-var node-capacity-limit uint u10000)
(define-data-var network-commission uint u5)
(define-data-var liquidation-rate uint u90)
(define-data-var total-network-capacity uint u1000000)
(define-data-var allocated-capacity uint u0)

(define-map node-resources principal uint)
(define-map node-credits principal uint)
(define-map resource-offers {node: principal} {units: uint, unit-price: uint})

(define-private (derive-commission (value uint))
  (/ (* value (var-get network-commission)) u100))

(define-private (derive-liquidation (units uint))
  (/ (* units (var-get compute-unit-rate) (var-get liquidation-rate)) u100))

(define-private (adjust-capacity (shift int))
  (let ((allocated (var-get allocated-capacity))
        (new-allocated (if (< shift 0)
                          (if (>= allocated (to-uint (- 0 shift)))
                              (- allocated (to-uint (- 0 shift))) u0)
                          (+ allocated (to-uint shift)))))
    (asserts! (<= new-allocated (var-get total-network-capacity)) err-capacity-overflow)
    (var-set allocated-capacity new-allocated)
    (ok true)))

(define-public (adjust-compute-rate (rate uint))
  (begin
    (asserts! (is-eq tx-sender network-operator) err-operator-only)
    (asserts! (> rate u0) err-rate-invalid)
    (var-set compute-unit-rate rate)
    (ok true)))

(define-public (adjust-network-commission (commission uint))
  (begin
    (asserts! (is-eq tx-sender network-operator) err-operator-only)
    (asserts! (<= commission u100) err-fee-invalid)
    (var-set network-commission commission)
    (ok true)))

(define-public (adjust-liquidation-rate (rate uint))
  (begin
    (asserts! (is-eq tx-sender network-operator) err-operator-only)
    (asserts! (<= rate u100) err-fee-invalid)
    (var-set liquidation-rate rate)
    (ok true)))

(define-public (adjust-network-capacity (capacity uint))
  (begin
    (asserts! (is-eq tx-sender network-operator) err-operator-only)
    (asserts! (>= capacity (var-get allocated-capacity)) err-capacity-invalid)
    (var-set total-network-capacity capacity)
    (ok true)))

(define-public (publish-resources (units uint) (unit-price uint))
  (let ((resources (default-to u0 (map-get? node-resources tx-sender)))
        (existing (get units (default-to {units: u0, unit-price: u0}
                   (map-get? resource-offers {node: tx-sender}))))
        (total-offered (+ units existing)))
    (asserts! (> units u0) err-quantity-invalid)
    (asserts! (> unit-price u0) err-rate-invalid)
    (asserts! (>= resources total-offered) err-inadequate-resources)
    (try! (adjust-capacity (to-int units)))
    (map-set resource-offers {node: tx-sender} {units: total-offered, unit-price: unit-price})
    (ok true)))

(define-public (unpublish-resources (units uint))
  (let ((offered (get units (default-to {units: u0, unit-price: u0}
                 (map-get? resource-offers {node: tx-sender})))))
    (asserts! (>= offered units) err-inadequate-resources)
    (try! (adjust-capacity (to-int (- units))))
    (map-set resource-offers {node: tx-sender}
             {units: (- offered units),
              unit-price: (get unit-price (default-to {units: u0, unit-price: u0}
                          (map-get? resource-offers {node: tx-sender})))})
    (ok true)))

(define-public (procure-resources (supplier principal) (units uint))
  (let ((offer (default-to {units: u0, unit-price: u0}
               (map-get? resource-offers {node: supplier})))
        (cost (* units (get unit-price offer)))
        (commission (derive-commission cost))
        (final-cost (+ cost commission))
        (supplier-resources (default-to u0 (map-get? node-resources supplier)))
        (client-credits (default-to u0 (map-get? node-credits tx-sender)))
        (supplier-credits (default-to u0 (map-get? node-credits supplier)))
        (operator-credits (default-to u0 (map-get? node-credits network-operator))))
    (asserts! (not (is-eq tx-sender supplier)) err-self-transaction)
    (asserts! (> units u0) err-quantity-invalid)
    (asserts! (>= (get units offer) units) err-inadequate-resources)
    (asserts! (>= supplier-resources units) err-inadequate-resources)
    (asserts! (>= client-credits final-cost) err-inadequate-resources)
    (map-set node-resources supplier (- supplier-resources units))
    (map-set resource-offers {node: supplier}
             {units: (- (get units offer) units), unit-price: (get unit-price offer)})
    (map-set node-credits tx-sender (- client-credits final-cost))
    (map-set node-resources tx-sender
             (+ (default-to u0 (map-get? node-resources tx-sender)) units))
    (map-set node-credits supplier (+ supplier-credits cost))
    (map-set node-credits network-operator (+ operator-credits commission))
    (ok true)))

(define-public (liquidate-resources (units uint))
  (let ((resources (default-to u0 (map-get? node-resources tx-sender)))
        (payout (derive-liquidation units))
        (operator-credits (default-to u0 (map-get? node-credits network-operator))))
    (asserts! (> units u0) err-quantity-invalid)
    (asserts! (>= resources units) err-inadequate-resources)
    (asserts! (>= operator-credits payout) err-liquidation-failed)
    (map-set node-resources tx-sender (- resources units))
    (map-set node-credits tx-sender
             (+ (default-to u0 (map-get? node-credits tx-sender)) payout))
    (map-set node-credits network-operator (- operator-credits payout))
    (map-set node-resources network-operator
             (+ (default-to u0 (map-get? node-resources network-operator)) units))
    (try! (adjust-capacity (to-int (- units))))
    (ok true)))

;; NEW FUNCTION 1: Deposit credits into the platform
(define-public (deposit-credits (amount uint))
  (begin
    (asserts! (> amount u0) err-quantity-invalid)
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    (map-set node-credits tx-sender
             (+ (default-to u0 (map-get? node-credits tx-sender)) amount))
    (ok true)))

;; NEW FUNCTION 2: Withdraw credits from the platform
(define-public (withdraw-credits (amount uint))
  (let ((credits (default-to u0 (map-get? node-credits tx-sender)))
        (caller tx-sender))
    (asserts! (> amount u0) err-quantity-invalid)
    (asserts! (>= credits amount) err-inadequate-resources)
    (map-set node-credits tx-sender (- credits amount))
    (try! (as-contract (stx-transfer? amount tx-sender caller)))
    (ok true)))

;; NEW FUNCTION 3: Transfer resources between nodes
(define-public (transfer-resources (recipient principal) (units uint))
  (let ((sender-resources (default-to u0 (map-get? node-resources tx-sender))))
    (asserts! (not (is-eq tx-sender recipient)) err-self-transaction)
    (asserts! (> units u0) err-quantity-invalid)
    (asserts! (>= sender-resources units) err-inadequate-resources)
    (map-set node-resources tx-sender (- sender-resources units))
    (map-set node-resources recipient
             (+ (default-to u0 (map-get? node-resources recipient)) units))
    (ok true)))

(define-read-only (query-compute-rate)
  (ok (var-get compute-unit-rate)))

(define-read-only (query-network-commission)
  (ok (var-get network-commission)))

(define-read-only (query-liquidation-rate)
  (ok (var-get liquidation-rate)))

(define-read-only (query-node-resources (node principal))
  (ok (default-to u0 (map-get? node-resources node))))

(define-read-only (query-node-credits (node principal))
  (ok (default-to u0 (map-get? node-credits node))))

(define-read-only (query-resource-offer (node principal))
  (ok (default-to {units: u0, unit-price: u0} (map-get? resource-offers {node: node}))))

(define-read-only (query-capacity-limit)
  (ok (var-get node-capacity-limit)))

(define-read-only (query-allocated-capacity)
  (ok (var-get allocated-capacity)))

(define-read-only (query-network-capacity)
  (ok (var-get total-network-capacity)))

(define-public (adjust-capacity-limit (limit uint))
  (begin
    (asserts! (is-eq tx-sender network-operator) err-operator-only)
    (asserts! (> limit u0) err-quantity-invalid)
    (var-set node-capacity-limit limit)
    (ok true)))