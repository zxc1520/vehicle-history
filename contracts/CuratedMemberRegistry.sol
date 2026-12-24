// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

contract CuratedMemberRegistry {

    // List of Error
    error InvalidAddress();
    error InvalidCouncilConfiguration();
    error NotCouncilMember();
    error AlreadyCuratedMember();
    error NotCuratedMember();
    error CannotRemoveCouncilMember();
    error ProposalNotFound();
    error AlreadyVoted();
    error ProposalAlreadyExecuted();
    error PendingProposalExists();

    // Enum and Structs
    enum Action {
        AddMember, 
        RemoveMember 
    }

    struct Proposal {
        address account;
        Action action;
        uint256 approvals;
        bool executed;
    }

    // State Variables
    mapping (address => bool) public isCouncil;
    mapping (address => bool) public isCuratedMember;

    mapping (uint256 => Proposal) public proposals;

    mapping (uint256 => mapping(address => bool))
        public hasVoted;

    mapping (address => uint256) public pendingProposalOf;

    address[] private councilMembers;
    address[] private curatedMembers;

    uint256 public proposalCount;
    uint256 public immutable quorum;

    // Events
    event MemberProposed(
        uint256 indexed proposalId,
        address indexed account,
        Action action,
        address indexed proposer
    );

    event ProposalVoted(
        uint256 indexed proposalId,
        address indexed voter,
        uint256 approvals
    );

    event MemberAdded(address indexed account);

    event MemberRemoved(address indexed account);

    event ProposalExecuted(
        uint256 indexed proposalId,
        address indexed account,
        Action action
    );

    // Modifiers
    modifier onlyCouncil() {
        if (!isCouncil[msg.sender]) {
            revert NotCouncilMember();
        }
        _;
    }

    constructor(
        address[] memory initialCouncil,
        uint256 requiredQuorum
    ) {
        if (
            initialCouncil.length == 0 ||
            requiredQuorum == 0 ||
            requiredQuorum > initialCouncil.length ||
            requiredQuorum <= initialCouncil.length / 2
        ) {
            revert InvalidCouncilConfiguration();
        }

        quorum = requiredQuorum;

        for (uint256 i=0; i < initialCouncil.length; i++) 
        {
            address member = initialCouncil[i];

            if (
                member == address(0) ||
                isCouncil[member]
            ) {
                revert InvalidAddress();
            }

            isCouncil[member] = true;
            isCuratedMember[member] = true;

            councilMembers.push(member);
            curatedMembers.push(member);

            emit MemberAdded(member);
        }
    }

    // Propose Membership Change
    function proposeMember(
        address account,
        Action action
    ) external onlyCouncil returns (uint256) {
        
        if (account == address(0)) {
            revert InvalidAddress();
        }

        if (pendingProposalOf[account] !=0) {
            revert PendingProposalExists();
        }

        if (action == Action.AddMember) {
            if (isCuratedMember[account]) {
                revert AlreadyCuratedMember();
            }
        } else {
            if (!isCuratedMember[account]) {
                revert NotCuratedMember();
            }

            if (isCouncil[account]) {
                revert CannotRemoveCouncilMember();
            }
        }

        proposalCount++;

        uint256 proposalId = proposalCount;

        proposals[proposalId] = Proposal({
            account: account,
            action: action,
            approvals: 0,
            executed: false
        });


        pendingProposalOf[account] = proposalId;

        emit MemberProposed(proposalId, account, action, msg.sender);

        _vote(proposalId, msg.sender);

        return proposalId;
    }

    function voteProposal(
        uint256 proposalId
    ) external onlyCouncil {
        _vote(proposalId, msg.sender);
    }

    function _vote(
        uint256 proposalId,
        address voter
    ) internal {
        
        Proposal storage proposal = proposals[proposalId];

        if (proposalId == 0 || proposalId > proposalCount) {
            revert ProposalNotFound();
        }

        if (proposal.executed) {
            revert ProposalAlreadyExecuted();
        }

        if (hasVoted[proposalId][voter]) {
            revert AlreadyVoted();
        }

        hasVoted[proposalId][voter] = true;
        proposal.approvals++;

        emit ProposalVoted(proposalId, voter, proposal.approvals);

        if (proposal.approvals >= quorum) {
            _executeProposal(proposalId);
        }

    }

    function _executeProposal(
        uint256 proposalId
    ) internal {
        
        Proposal storage proposal = proposals[proposalId];

        proposal.executed = true;

        address account = proposal.account;

        if (proposal.action == Action.AddMember) {
            isCuratedMember[account] = true;
            curatedMembers.push(account);

            emit MemberAdded(account);
        } else {
            isCuratedMember[account] = false;
            _removeMemberFromArray(account);

            emit MemberRemoved(account);
        }

        pendingProposalOf[account] = 0;

        emit ProposalExecuted(proposalId, account, proposal.action);

    }

    function _removeMemberFromArray(
        address account
    ) internal  {
        
        uint256 length = curatedMembers.length;

        for (uint256 i=0; i < length; i++) 
        {
            if (curatedMembers[i] == account) {
                
                curatedMembers[i] = curatedMembers[length - 1];
                curatedMembers.pop();

                break;
            }
        }
    }

    function getCounilMembers() 
        external 
        view 
        returns (address[] memory)
    {
        return councilMembers;
    }

    function getCuratedMember()
        external 
        view 
        returns (uint256)
    {
        return curatedMembers.length;
    }

    function getProposal(
        uint256 proposalId
    ) 
        external 
        view 
        returns (
            address account,
            Action action,
            uint256 approvals,
            bool executed
        )
    {
        if (proposalId == 0 || proposalId > proposalCount) {
            revert ProposalNotFound();
        }

        Proposal storage proposal = proposals[proposalId];

        return (
            proposal.account,
            proposal.action,
            proposal.approvals,
            proposal.executed
        );       
    }
}