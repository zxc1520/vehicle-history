
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

interface ICuratedMemberRegistry {
    function isCuratedMember(address account) external view returns (bool);
}

contract VehiChainRoleRegistry is ReentrancyGuard {
    using SafeERC20 for IERC20;

    // =============================================================
    // ENUMS
    // Keep this order aligned with VehicleHistory.IssuerRole.
    // =============================================================

    enum Role {
        None,
        Workshop,
        Insurance,
        Dealer,
        Notary
    }

    enum Status {
        None,
        Pending,
        Challenged,
        Approved,
        Rejected,
        Renounced
    }

    // =============================================================
    // STRUCTS
    // =============================================================

    struct Application {
        address applicant;
        address challenger;
        Role role;
        Status status;

        uint64 submittedAt;
        uint64 challengeDeadline;
        uint64 votingDeadline;

        uint32 votesForApplicant;
        uint32 votesForChallenge;

        bytes32 documentHash;
        bytes32 challengeEvidenceHash;
    }

    // =============================================================
    // CUSTOM ERRORS
    // =============================================================

    error InvalidAddress();
    error InvalidConfiguration();
    error InvalidRole();
    error InvalidDocumentHash();
    error InvalidEvidenceHash();
    error TimestampOverflow();

    error NotCuratedMember();
    error ApplicantCannotChallenge();
    error ConflictOfInterest();

    error RoleAlreadyActive();
    error RoleNotActive();
    error ApplicationAlreadyPending();
    error ApplicationNotPending();
    error ApplicationNotChallenged();

    error ChallengeWindowClosed();
    error ChallengeWindowNotClosed();
    error VotingWindowClosed();
    error VotingWindowNotClosed();

    error AlreadyVoted();

    // =============================================================
    // IMMUTABLE CONFIGURATION
    // =============================================================

    IERC20 public immutable stakingToken;

    ICuratedMemberRegistry public immutable curatedMemberRegistry;

    address public immutable treasury;

    uint256 public immutable stakeAmount;
    uint256 public immutable challengeBond;

    uint64 public immutable challengePeriod;
    uint64 public immutable votingPeriod;

    uint32 public immutable minVotes;

    // Basis points: 5000 = 50%.
    uint16 public immutable challengerRewardBps;

    // =============================================================
    // STATE
    // =============================================================

    uint256 public nextApplicationId = 1;

    mapping(uint256 => Application) public applications;

    // One pending application per wallet and role.
    mapping(address => mapping(Role => uint256))
        public pendingApplicationId;

    // The application that activated a role.
    mapping(address => mapping(Role => uint256))
        public activeRoleApplicationId;

    // One bit per role, instead of a nested boolean mapping.
    mapping(address => uint256) public activeRoleBitmap;

    // One vote per wallet for each application.
    mapping(uint256 => mapping(address => bool))
        public hasVoted;

    // =============================================================
    // EVENTS
    // =============================================================

    event ApplicationSubmitted(
        uint256 indexed applicationId,
        address indexed applicant,
        Role indexed role,
        bytes32 documentHash,
        uint64 challengeDeadline,
        string documentURI
    );

    event ApplicationChallenged(
        uint256 indexed applicationId,
        address indexed challenger,
        bytes32 evidenceHash,
        uint64 votingDeadline,
        string evidenceURI
    );

    event VoteCast(
        uint256 indexed applicationId,
        address indexed voter,
        bool supportChallenge
    );

    event RoleActivated(
        uint256 indexed applicationId,
        address indexed account,
        Role indexed role
    );

    event ApplicationResolved(
        uint256 indexed applicationId,
        Status status,
        uint32 votesForApplicant,
        uint32 votesForChallenge
    );

    event RoleRenounced(
        uint256 indexed applicationId,
        address indexed account,
        Role indexed role,
        uint256 returnedStake
    );

    // =============================================================
    // CONSTRUCTOR
    // =============================================================

    constructor(
        address tokenAddress,
        address curatedRegistryAddress,
        address treasuryAddress,
        uint256 stakeAmount_,
        uint256 challengeBond_,
        uint64 challengePeriod_,
        uint64 votingPeriod_,
        uint32 minVotes_,
        uint16 challengerRewardBps_
    ) {
        if (
            tokenAddress == address(0) ||
            curatedRegistryAddress == address(0) ||
            treasuryAddress == address(0) ||
            tokenAddress.code.length == 0 ||
            curatedRegistryAddress.code.length == 0
        ) {
            revert InvalidAddress();
        }

        if (
            stakeAmount_ == 0 ||
            challengeBond_ == 0 ||
            challengePeriod_ == 0 ||
            votingPeriod_ == 0 ||
            minVotes_ < 2 ||
            challengerRewardBps_ > 10_000
        ) {
            revert InvalidConfiguration();
        }

        stakingToken = IERC20(tokenAddress);

        curatedMemberRegistry =
            ICuratedMemberRegistry(curatedRegistryAddress);

        treasury = treasuryAddress;

        stakeAmount = stakeAmount_;
        challengeBond = challengeBond_;

        challengePeriod = challengePeriod_;
        votingPeriod = votingPeriod_;

        minVotes = minVotes_;
        challengerRewardBps = challengerRewardBps_;
    }

    // =============================================================
    // 1. SUBMIT ROLE APPLICATION
    // =============================================================

    function submitApplication(
        Role role,
        bytes32 documentHash,
        string calldata documentURI
    )
        external
        nonReentrant
        returns (uint256 applicationId)
    {
        if (role == Role.None) {
            revert InvalidRole();
        }

        if (documentHash == bytes32(0)) {
            revert InvalidDocumentHash();
        }

        if (_hasRole(msg.sender, uint8(role))) {
            revert RoleAlreadyActive();
        }

        if (pendingApplicationId[msg.sender][role] != 0) {
            revert ApplicationAlreadyPending();
        }

        uint256 deadline =
            block.timestamp + uint256(challengePeriod);

        if (
            deadline > type(uint64).max ||
            block.timestamp > type(uint64).max
        ) {
            revert TimestampOverflow();
        }

        applicationId = nextApplicationId++;

        applications[applicationId] = Application({
            applicant: msg.sender,
            challenger: address(0),
            role: role,
            status: Status.Pending,
            submittedAt: uint64(block.timestamp),
            challengeDeadline: uint64(deadline),
            votingDeadline: 0,
            votesForApplicant: 0,
            votesForChallenge: 0,
            documentHash: documentHash,
            challengeEvidenceHash: bytes32(0)
        });

        pendingApplicationId[msg.sender][role] =
            applicationId;

        // Pull applicant's stake into this contract.
        stakingToken.safeTransferFrom(
            msg.sender,
            address(this),
            stakeAmount
        );

        emit ApplicationSubmitted(
            applicationId,
            msg.sender,
            role,
            documentHash,
            uint64(deadline),
            documentURI
        );
    }

    // =============================================================
    // 2. CHALLENGE APPLICATION
    // =============================================================

    function challengeApplication(
        uint256 applicationId,
        bytes32 evidenceHash,
        string calldata evidenceURI
    )
        external
        nonReentrant
    {
        _requireCuratedMember(msg.sender);

        Application storage app = applications[applicationId];

        if (app.status != Status.Pending) {
            revert ApplicationNotPending();
        }

        if (msg.sender == app.applicant) {
            revert ApplicantCannotChallenge();
        }

        if (block.timestamp >= app.challengeDeadline) {
            revert ChallengeWindowClosed();
        }

        if (evidenceHash == bytes32(0)) {
            revert InvalidEvidenceHash();
        }

        uint256 deadline =
            block.timestamp + uint256(votingPeriod);

        if (deadline > type(uint64).max) {
            revert TimestampOverflow();
        }

        // Effects.
        app.status = Status.Challenged;
        app.challenger = msg.sender;
        app.challengeEvidenceHash = evidenceHash;
        app.votingDeadline = uint64(deadline);

        // Interaction.
        stakingToken.safeTransferFrom(
            msg.sender,
            address(this),
            challengeBond
        );

        emit ApplicationChallenged(
            applicationId,
            msg.sender,
            evidenceHash,
            uint64(deadline),
            evidenceURI
        );
    }

    // =============================================================
    // 3. VOTE ON CHALLENGE
    // =============================================================

    function voteOnChallenge(
        uint256 applicationId,
        bool supportChallenge
    )
        external
    {
        _requireCuratedMember(msg.sender);

        Application storage app = applications[applicationId];

        if (app.status != Status.Challenged) {
            revert ApplicationNotChallenged();
        }

        if (block.timestamp >= app.votingDeadline) {
            revert VotingWindowClosed();
        }

        // Applicant and challenger cannot vote on their own dispute.
        if (
            msg.sender == app.applicant ||
            msg.sender == app.challenger
        ) {
            revert ConflictOfInterest();
        }

        if (hasVoted[applicationId][msg.sender]) {
            revert AlreadyVoted();
        }

        hasVoted[applicationId][msg.sender] = true;

        if (supportChallenge) {
            app.votesForChallenge++;
        } else {
            app.votesForApplicant++;
        }

        emit VoteCast(
            applicationId,
            msg.sender,
            supportChallenge
        );
    }

    // =============================================================
    // 4A. FINALIZE APPLICATION WITHOUT CHALLENGE
    // =============================================================

    function finalizeApplication(
        uint256 applicationId
    )
        external
    {
        Application storage app = applications[applicationId];

        if (app.status != Status.Pending) {
            revert ApplicationNotPending();
        }

        if (block.timestamp < app.challengeDeadline) {
            revert ChallengeWindowNotClosed();
        }

        app.status = Status.Approved;

        _activateRole(applicationId, app);

        emit ApplicationResolved(
            applicationId,
            app.status,
            app.votesForApplicant,
            app.votesForChallenge
        );
    }

    // =============================================================
    // 4B. FINALIZE CHALLENGE
    // =============================================================

    function finalizeChallenge(
        uint256 applicationId
    )
        external
        nonReentrant
    {
        Application storage app = applications[applicationId];

        if (app.status != Status.Challenged) {
            revert ApplicationNotChallenged();
        }

        if (block.timestamp < app.votingDeadline) {
            revert VotingWindowNotClosed();
        }

        uint256 totalVotes =
            uint256(app.votesForApplicant) +
            uint256(app.votesForChallenge);

        bool challengeSucceeded =
            totalVotes >= minVotes &&
            app.votesForChallenge > app.votesForApplicant;

        if (challengeSucceeded) {
            // Challenge wins. Applicant is rejected.
            app.status = Status.Rejected;

            pendingApplicationId[app.applicant][app.role] = 0;

            // Return the challenger's bond.
            if (challengeBond > 0) {
                stakingToken.safeTransfer(
                    app.challenger,
                    challengeBond
                );
            }

            // Slash applicant's stake.
            uint256 challengerReward =
                (stakeAmount * challengerRewardBps) / 10_000;

            uint256 treasuryShare =
                stakeAmount - challengerReward;

            if (challengerReward > 0) {
                stakingToken.safeTransfer(
                    app.challenger,
                    challengerReward
                );
            }

            if (treasuryShare > 0) {
                stakingToken.safeTransfer(
                    treasury,
                    treasuryShare
                );
            }

        } else {
            // Challenge fails or quorum is not reached.
            // Applicant is approved; stake remains locked.
            app.status = Status.Approved;

            _activateRole(applicationId, app);

            // Failed challenger's bond goes to treasury.
            if (challengeBond > 0) {
                stakingToken.safeTransfer(
                    treasury,
                    challengeBond
                );
            }
        }

        emit ApplicationResolved(
            applicationId,
            app.status,
            app.votesForApplicant,
            app.votesForChallenge
        );
    }

    // =============================================================
    // 5. RENOUNCE ACTIVE ROLE AND RETURN STAKE
    // =============================================================

    function renounceRole(
        Role role
    )
        external
        nonReentrant
    {
        if (role == Role.None) {
            revert InvalidRole();
        }

        uint256 roleBit = uint256(1) << uint8(role);

        if ((activeRoleBitmap[msg.sender] & roleBit) == 0) {
            revert RoleNotActive();
        }

        uint256 applicationId =
            activeRoleApplicationId[msg.sender][role];

        Application storage app = applications[applicationId];

        // Effects before token transfer.
        activeRoleBitmap[msg.sender] &= ~roleBit;

        activeRoleApplicationId[msg.sender][role] = 0;

        app.status = Status.Renounced;

        // Return the locked stake to the role holder.
        stakingToken.safeTransfer(
            msg.sender,
            stakeAmount
        );

        emit RoleRenounced(
            applicationId,
            msg.sender,
            role,
            stakeAmount
        );
    }

    // =============================================================
    // INTERNAL FUNCTIONS
    // =============================================================

    function _requireCuratedMember(
        address account
    )
        internal
        view
    {
        if (!curatedMemberRegistry.isCuratedMember(account)) {
            revert NotCuratedMember();
        }
    }

    function _activateRole(
        uint256 applicationId,
        Application storage app
    )
        internal
    {
        uint256 roleBit = uint256(1) << uint8(app.role);

        activeRoleBitmap[app.applicant] |= roleBit;

        activeRoleApplicationId[app.applicant][app.role] =
            applicationId;

        pendingApplicationId[app.applicant][app.role] = 0;

        emit RoleActivated(
            applicationId,
            app.applicant,
            app.role
        );
    }

    // =============================================================
    // READ FUNCTIONS
    // =============================================================

    // Compatible with VehicleHistory role checks:
    // 1 = Workshop, 2 = Insurance, 3 = Dealer, 4 = Notary.
    function hasRole(
        address account,
        uint8 role
    )
        external
        view
        returns (bool)
    {
        if (role == 0 || role > uint8(Role.Notary)) {
            return false;
        }

        uint256 roleBit = uint256(1) << role;

        return (activeRoleBitmap[account] & roleBit) != 0;
    }

    // Internal function for contract-level role checks.
    function _hasRole(
        address account,
        uint8 role
    )
        internal
        view
        returns (bool)
    {
        if (role == 0 || role > uint8(Role.Notary)) {
            return false;
        }

        uint256 roleBit = uint256(1) << role;

        return (activeRoleBitmap[account] & roleBit) != 0;
    }
}
