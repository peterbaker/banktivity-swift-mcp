// Copyright (c) 2026 Steve Flinter. MIT License.

import Foundation
import BanktivityLib
import MCP

/// Register account-related MCP tools
func registerAccountTools(registry: ToolRegistry, accounts: AccountRepository, tags: TagRepository, writeGuard: WriteGuard) {
    // list_accounts
    registry.register(
        name: "list_accounts",
        description: "List all accounts in Banktivity with their types and current balances",
        inputSchema: ToolHelpers.schema(properties: [
            "include_hidden": ToolHelpers.property(type: "boolean", description: "Include hidden accounts"),
            "include_categories": ToolHelpers.property(type: "boolean", description: "Include income/expense categories"),
        ])
    ) { arguments in
        let includeHidden = ToolHelpers.getBool(arguments, key: "include_hidden")
        let includeCategories = ToolHelpers.getBool(arguments, key: "include_categories")

        let result = try accounts.listWithBalances(
            includeHidden: includeHidden,
            includeCategories: includeCategories
        )
        return try ToolHelpers.jsonResponse(result)
    }

    // get_account_balance
    registry.register(
        name: "get_account_balance",
        description: "Get the current balance for a specific account",
        inputSchema: ToolHelpers.schema(properties: [
            "account_id": ToolHelpers.property(type: "number", description: "The account ID"),
            "account_name": ToolHelpers.property(type: "string", description: "The account name (alternative to account_id)"),
        ])
    ) { arguments in
        let accountId = try resolveAccountId(accounts: accounts, arguments: arguments)

        let breakdown = try accounts.getBalanceBreakdown(accountId: accountId)
        let balance = breakdown.cash + breakdown.holdingsValue
        let account = try accounts.get(accountId: accountId)

        return ToolHelpers.jsonResponse([
            "accountId": accountId,
            "accountName": account?.name ?? "Unknown",
            "balance": balance,
            "cashBalance": breakdown.cash,
            "holdingsValue": breakdown.holdingsValue,
            "formattedBalance": ToolHelpers.formatCurrency(balance, currency: account?.currency ?? "EUR"),
        ] as [String: Any])
    }

    // get_spending_by_category
    registry.register(
        name: "get_spending_by_category",
        description: "Get spending breakdown by expense category",
        inputSchema: ToolHelpers.schema(properties: [
            "start_date": ToolHelpers.property(type: "string", description: "Start date in ISO format (YYYY-MM-DD)"),
            "end_date": ToolHelpers.property(type: "string", description: "End date in ISO format (YYYY-MM-DD)"),
        ])
    ) { arguments in
        let startDate = ToolHelpers.getString(arguments, key: "start_date")
        let endDate = ToolHelpers.getString(arguments, key: "end_date")

        let spending = try accounts.getCategoryAnalysis(
            type: "expense", startDate: startDate, endDate: endDate
        )
        return try ToolHelpers.jsonResponse(spending)
    }

    // get_income_by_category
    registry.register(
        name: "get_income_by_category",
        description: "Get income breakdown by income category",
        inputSchema: ToolHelpers.schema(properties: [
            "start_date": ToolHelpers.property(type: "string", description: "Start date in ISO format (YYYY-MM-DD)"),
            "end_date": ToolHelpers.property(type: "string", description: "End date in ISO format (YYYY-MM-DD)"),
        ])
    ) { arguments in
        let startDate = ToolHelpers.getString(arguments, key: "start_date")
        let endDate = ToolHelpers.getString(arguments, key: "end_date")

        let income = try accounts.getCategoryAnalysis(
            type: "income", startDate: startDate, endDate: endDate
        )
        return try ToolHelpers.jsonResponse(income)
    }

    // get_net_worth
    registry.register(
        name: "get_net_worth",
        description: "Calculate current net worth (assets minus liabilities) on a cash basis, including security-trade cash. Does NOT mark security holdings to market; use get_security_holdings for position values.",
        inputSchema: ToolHelpers.schema(properties: [:])
    ) { _ in
        let netWorth = try accounts.getNetWorth()
        return try ToolHelpers.jsonResponse(netWorth)
    }

    // update_account
    registry.register(
        name: "update_account",
        description: "Update mutable metadata on a bank or investment account: name, account type/class, or hidden flag. Cannot modify income/expense categories.",
        inputSchema: ToolHelpers.schema(properties: [
            "account_id": ToolHelpers.property(type: "number", description: "Account ID"),
            "account_name": ToolHelpers.property(type: "string", description: "Account name (alternative to account_id)"),
            "name": ToolHelpers.property(type: "string", description: "New account name"),
            "type": ToolHelpers.property(type: "string", description: "New account type: real-estate, cash, checking, savings, fsa-hsa, money-market, investment, retirement, education, student-loan, loan, credit-card"),
            "account_class": ToolHelpers.property(type: "number", description: "Raw accountClass integer (alternative to type)"),
            "hidden": ToolHelpers.property(type: "boolean", description: "Whether to hide the account"),
        ])
    ) { arguments in
        if let msg = await writeGuard.guardWriteAccess() {
            return ToolHelpers.errorResponse(msg)
        }
        let accountId = try resolveAccountId(accounts: accounts, arguments: arguments)

        let newName = ToolHelpers.getString(arguments, key: "name")
        let hidden: Bool? = arguments?["hidden"].flatMap { v in
            if case .bool(let b) = v { return b }
            return nil
        }

        var newAccountClass: Int? = ToolHelpers.getInt(arguments, key: "account_class")
        if newAccountClass == nil, let typeName = ToolHelpers.getString(arguments, key: "type") {
            let typeMap: [String: Int] = [
                "real-estate": AccountClass.realEstate,
                "cash": AccountClass.cash,
                "checking": AccountClass.checking,
                "savings": AccountClass.savings,
                "fsa-hsa": AccountClass.fsaHsa,
                "money-market": AccountClass.moneyMarket,
                "investment": AccountClass.investment,
                "retirement": AccountClass.retirement,
                "education": AccountClass.education,
                "student-loan": AccountClass.studentLoan,
                "loan": AccountClass.loan,
                "credit-card": AccountClass.creditCard,
            ]
            guard let cls = typeMap[typeName] else {
                return ToolHelpers.errorResponse("Unknown type '\(typeName)'. Valid: \(typeMap.keys.sorted().joined(separator: ", "))")
            }
            newAccountClass = cls
        }

        let result = try accounts.update(
            accountId: accountId,
            name: newName,
            accountClass: newAccountClass,
            hidden: hidden
        )
        return try ToolHelpers.jsonResponse(result)
    }

    // get_summary
    registry.register(
        name: "get_summary",
        description: "Get a summary of the Banktivity database including account counts and transaction totals",
        inputSchema: ToolHelpers.schema(properties: [:])
    ) { [weak tags] _ in
        let tagCount = try tags?.list().count ?? 0
        let summary = try accounts.getSummary(tagCount: tagCount)
        return try ToolHelpers.jsonResponse(summary)
    }
}

// MARK: - Account Resolution Helper

func resolveAccountId(
    accounts: AccountRepository,
    arguments: [String: Value]?
) throws -> Int {
    try accounts.resolveAccountId(
        id: ToolHelpers.getInt(arguments, key: "account_id"),
        name: ToolHelpers.getString(arguments, key: "account_name")
    )
}
