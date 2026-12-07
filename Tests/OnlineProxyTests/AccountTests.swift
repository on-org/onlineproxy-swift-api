/// `client.account` through a fake transport with the captures as answers.
import Foundation
import XCTest

@testable import OnlineProxy

final class AccountTests: XCTestCase {
    func testPaymentAmountsAreNumbersBonusMayBeNull() async throws {
        let (client, transport) = fakeClient([.fixture("get_api_v1_user_payment_200")])
        let balances = try await client.account.payment()
        let payment = try XCTUnwrap(balances.payment)
        XCTAssertEqual(payment.balance, Decimal(string: "97.5"))
        XCTAssertEqual(payment.spent, Decimal(string: "2.5"))
        XCTAssertEqual(payment.incomeUsd, 0)
        XCTAssertEqual(payment.idUser, 288)
        XCTAssertNil(balances.bonus)
        let call = try await transport.last()
        XCTAssertEqual(call.path, "v1/user/payment")
    }

    func testCheckBalanceSendsPriceAndCount() async throws {
        let (client, transport) = fakeClient([
            .fixture("get_api_v1_user_payment_check-balance_200"),
            .fixture("get_api_v1_user_payment_check-balance_422", status: 422),
        ])
        let check = try await client.account.checkBalance(price: "1.00", count: 1)
        XCTAssertEqual(
            check,
            BalanceCheck(
                enough: true, lack: "0.00", bonusUsage: "0.00", bonusLeft: "0.00", bonusCredit: "0.15",
                balanceUsage: "1.00", balanceLeft: "96.50"))
        let error = await caught { try await client.account.checkBalance(price: "", count: 0) }
        XCTAssertEqual(error?.kind, "validation")
        XCTAssertEqual(error?.errors["count"], ["The count field is required."])
        let calls = await transport.calls
        XCTAssertEqual(calls[0].path, "v1/user/payment/check-balance")
        XCTAssertEqual(calls[0].query, ["price=1.00", "count=1"])
    }

    func testPeriodsUnwrapped() async throws {
        let (client, transport) = fakeClient([.fixture("get_api_v1_config_periods_200")])
        let periods = try await client.account.periods()
        XCTAssertEqual(periods, [1, 7, 14])
        let call = try await transport.last()
        XCTAssertEqual(call.path, "v1/config/periods")
    }

    func testFeePercentANumberMinAString() async throws {
        let (client, transport) = fakeClient([.fixture("get_api_v1_config_fee_200")])
        let fee = try await client.account.fee()
        XCTAssertEqual(fee, Fee(percent: 30, min: "0.30"))
        let call = try await transport.last()
        XCTAssertEqual(call.path, "v1/config/fee")
    }
}
