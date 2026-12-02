// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

/*
 * PlatomusPass
 *
 * The day pass the Platomus app asks for before a wallet can USE it: mint a
 * ladder, trade, buy or sell keys, launch a coin, found or join a clan.
 * Looking stays free; nothing here gates reading.
 *
 * A pass is a timestamp. Paying sets
 *
 *     passUntil[payer] = max(now, passUntil[payer]) + passLength
 *
 * so a wallet that pays while its pass is still running adds a full period on
 * top instead of losing what it had left. passLength is one day at launch.
 *
 * Two ways to pay, both in the payer's own transaction:
 *
 *   payWithHype   exactly `hypeFee` in HYPE (0.0001 HYPE at launch). The HYPE
 *                 collects here; `sweep` (anyone may call it) sends all of it
 *                 to the buyback wallet, which buys $PLATOMUS with it and
 *                 burns what it bought.
 *
 *   payWithBurn   once the owner has set the $PLATOMUS token, `burnAmount`
 *                 (10,000 $PLATOMUS) moves from the payer straight to the dead
 *                 address. This contract never holds the tokens.
 *
 * Money rules:
 *
 *   The only funds this contract ever holds are HYPE tolls, and the only place
 *   they can go is `buyback`. There is no withdraw-to-owner and no way for the
 *   owner to move a payer's tokens: the burn path moves exactly `burnAmount`,
 *   only to the dead address, only inside the payer's own call.
 *
 *   The token and the burn amount are set once and can never change, so a
 *   payer's approval can never be stretched into a larger burn later.
 *
 *   The HYPE fee is capped at MAX_HYPE_FEE (0.01 HYPE) forever, and the pass
 *   length is bounded to [1 hour, 30 days]. Changing either never shortens a
 *   pass already bought: passes are stored as end times, not as lengths.
 *
 *   A reentrancy lock guards every function that moves value. It lives in a
 *   plain storage slot, as in PlatomusKeys: a little more gas, the same
 *   behaviour on any EVM this bytecode could ever run on.
 *
 * Owner powers: set the token once, set the HYPE fee (within the cap), open or
 * close the HYPE path, set the pass length (within bounds), set the buyback
 * wallet, pause new passes, two-step ownership. Renouncing is disabled so the
 * buyback wallet can always be repointed.
 *
 * HYPE is Elysium's native coin, so Solidity's `1 ether` unit is 1e18 HYPE wei.
 */

interface IERC20Decimals {
    function decimals() external view returns (uint8);
}

contract PlatomusPass {
    // ------------------------------------------------------------ constants

    address public constant DEAD = 0x000000000000000000000000000000000000dEaD;
    /// The HYPE toll can never be set above 0.01 HYPE.
    uint256 public constant MAX_HYPE_FEE = 0.01 ether;
    uint256 public constant MIN_PASS_LENGTH = 1 hours;
    uint256 public constant MAX_PASS_LENGTH = 30 days;

    // ---------------------------------------------------------------- state

    address public owner;
    address public pendingOwner;
    /// Receives the swept HYPE; buys $PLATOMUS with it and burns it.
    address public buyback;
    /// $PLATOMUS. Zero until the owner sets it, once.
    address public token;
    /// Token units burned per pass (10,000 whole tokens), set with the token.
    uint256 public burnAmount;
    /// HYPE wei per pass.
    uint256 public hypeFee;
    /// Seconds one payment adds to a pass.
    uint256 public passLength;
    bool public hypeOpen = true;
    bool public paused;

    /// When each wallet's pass ends (unix seconds). Zero: never paid.
    mapping(address => uint256) public passUntil;

    uint256 public passesPaidHype;
    uint256 public passesPaidBurn;
    /// Token units sent to DEAD through this contract.
    uint256 public totalBurned;
    /// HYPE sent to the buyback wallet.
    uint256 public totalSwept;

    uint256 private _lock = 1;

    // --------------------------------------------------------------- events

    event PaidHype(address indexed payer, uint256 hype, uint256 until);
    event PaidBurn(address indexed payer, uint256 burned, uint256 until);
    event Swept(address indexed to, uint256 hype);
    event TokenSet(address indexed token, uint256 burnAmount);
    event HypeFeeSet(uint256 hypeFee);
    event HypeOpenSet(bool open);
    event PassLengthSet(uint256 passLength);
    event BuybackSet(address indexed buyback);
    event PausedSet(bool paused);
    event OwnershipTransferStarted(address indexed previousOwner, address indexed newOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    // --------------------------------------------------------------- errors

    error IsPaused();
    error WrongFee(uint256 sent, uint256 fee);
    error HypeClosed();
    error NoToken();
    error TokenAlreadySet();
    error BurnFailed();
    error FeeTooHigh();
    error BadPassLength(uint256 passLength);
    error ZeroAddress();
    error ZeroAmount();
    error NotOwner();
    error NotPendingOwner();
    error RenounceDisabled();
    error Reentrancy();
    error SweepFailed();
    error NoDirectPayments();

    // ------------------------------------------------------------ modifiers

    modifier nonReentrant() {
        if (_lock != 1) revert Reentrancy();
        _lock = 2;
        _;
        _lock = 1;
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    modifier live() {
        if (paused) revert IsPaused();
        _;
    }

    // ---------------------------------------------------------- constructor

    constructor(address owner_, address buyback_, uint256 hypeFee_, uint256 passLength_) {
        if (owner_ == address(0) || buyback_ == address(0)) revert ZeroAddress();
        if (hypeFee_ == 0) revert ZeroAmount();
        if (hypeFee_ > MAX_HYPE_FEE) revert FeeTooHigh();
        if (passLength_ < MIN_PASS_LENGTH || passLength_ > MAX_PASS_LENGTH) {
            revert BadPassLength(passLength_);
        }
        owner = owner_;
        buyback = buyback_;
        hypeFee = hypeFee_;
        passLength = passLength_;
        emit OwnershipTransferred(address(0), owner_);
        emit BuybackSet(buyback_);
        emit HypeFeeSet(hypeFee_);
        emit PassLengthSet(passLength_);
    }

    /// @dev Only payWithHype takes HYPE. A bare transfer would buy nothing.
    receive() external payable {
        revert NoDirectPayments();
    }

    // ----------------------------------------------------------------- pay

    /// @notice Buy one pass period with exactly `hypeFee` HYPE. Returns when the pass now ends.
    function payWithHype() external payable nonReentrant live returns (uint256 until) {
        if (!hypeOpen) revert HypeClosed();
        if (msg.value != hypeFee) revert WrongFee(msg.value, hypeFee);
        until = _extend(msg.sender);
        passesPaidHype += 1;
        emit PaidHype(msg.sender, msg.value, until);
    }

    /// @notice Buy one pass period by burning `burnAmount` $PLATOMUS (approve this contract for it first).
    function payWithBurn() external nonReentrant live returns (uint256 until) {
        address t = token;
        if (t == address(0)) revert NoToken();
        uint256 amount = burnAmount;
        until = _extend(msg.sender);
        passesPaidBurn += 1;
        totalBurned += amount;
        // Last, after the books: the token is an outside contract.
        _transferFrom(t, msg.sender, DEAD, amount);
        emit PaidBurn(msg.sender, amount, until);
    }

    /// @notice Send every HYPE toll collected so far to the buyback wallet. Anyone may call it.
    function sweep() external nonReentrant returns (uint256 amount) {
        amount = address(this).balance;
        if (amount == 0) return 0;
        totalSwept += amount;
        address to = buyback;
        (bool ok,) = to.call{value: amount}("");
        if (!ok) revert SweepFailed();
        emit Swept(to, amount);
    }

    // ---------------------------------------------------------------- reads

    /// @notice True while `who` holds a pass that has not ended.
    function hasPass(address who) external view returns (bool) {
        return passUntil[who] > block.timestamp;
    }

    /// @notice Everything the app needs in one call.
    function state()
        external
        view
        returns (
            address token_,
            uint256 burnAmount_,
            uint256 hypeFee_,
            bool hypeOpen_,
            bool paused_,
            uint256 passLength_,
            uint256 collected
        )
    {
        return (token, burnAmount, hypeFee, hypeOpen, paused, passLength, address(this).balance);
    }

    // ---------------------------------------------------------------- owner

    /// @notice Set $PLATOMUS and the burn per pass in whole tokens (10,000). Once only.
    function setToken(address token_, uint256 wholeTokens) external onlyOwner {
        if (token != address(0)) revert TokenAlreadySet();
        if (token_ == address(0) || token_.code.length == 0) revert ZeroAddress();
        if (wholeTokens == 0) revert ZeroAmount();
        uint256 amount = wholeTokens * 10 ** uint256(IERC20Decimals(token_).decimals());
        token = token_;
        burnAmount = amount;
        emit TokenSet(token_, amount);
    }

    function setHypeFee(uint256 hypeFee_) external onlyOwner {
        if (hypeFee_ == 0) revert ZeroAmount();
        if (hypeFee_ > MAX_HYPE_FEE) revert FeeTooHigh();
        hypeFee = hypeFee_;
        emit HypeFeeSet(hypeFee_);
    }

    function setHypeOpen(bool open) external onlyOwner {
        hypeOpen = open;
        emit HypeOpenSet(open);
    }

    /// @notice New length for passes bought from now on. Passes already bought keep their end time.
    function setPassLength(uint256 passLength_) external onlyOwner {
        if (passLength_ < MIN_PASS_LENGTH || passLength_ > MAX_PASS_LENGTH) {
            revert BadPassLength(passLength_);
        }
        passLength = passLength_;
        emit PassLengthSet(passLength_);
    }

    function setBuyback(address buyback_) external onlyOwner {
        if (buyback_ == address(0)) revert ZeroAddress();
        buyback = buyback_;
        emit BuybackSet(buyback_);
    }

    /// @notice Stop selling passes. Passes already bought keep running; sweep still works.
    function setPaused(bool isPaused) external onlyOwner {
        paused = isPaused;
        emit PausedSet(isPaused);
    }

    function transferOwnership(address newOwner) external onlyOwner {
        pendingOwner = newOwner;
        emit OwnershipTransferStarted(owner, newOwner);
    }

    function acceptOwnership() external {
        if (msg.sender != pendingOwner) revert NotPendingOwner();
        emit OwnershipTransferred(owner, msg.sender);
        owner = msg.sender;
        pendingOwner = address(0);
    }

    function renounceOwnership() external pure {
        revert RenounceDisabled();
    }

    // ------------------------------------------------------------ internals

    function _extend(address who) private returns (uint256 until) {
        uint256 current = passUntil[who];
        uint256 start = current > block.timestamp ? current : block.timestamp;
        until = start + passLength;
        passUntil[who] = until;
    }

    /// @dev transferFrom that accepts tokens returning nothing and rejects tokens returning false or having no code.
    function _transferFrom(address t, address from, address to, uint256 amount) private {
        bool ok;
        assembly ("memory-safe") {
            let p := mload(0x40)
            mstore(p, 0x23b872dd00000000000000000000000000000000000000000000000000000000)
            mstore(add(p, 4), and(from, 0xffffffffffffffffffffffffffffffffffffffff))
            mstore(add(p, 36), and(to, 0xffffffffffffffffffffffffffffffffffffffff))
            mstore(add(p, 68), amount)
            ok := call(gas(), t, 0, p, 100, 0, 32)
            switch returndatasize()
            case 0 { ok := and(ok, gt(extcodesize(t), 0)) }
            default { ok := and(ok, and(iszero(lt(returndatasize(), 32)), eq(mload(0), 1))) }
        }
        if (!ok) revert BurnFailed();
    }
}
